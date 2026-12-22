class ConceptualExamsController < ApplicationController
  has_scope :page, default: 1
  has_scope :per, default: 10

  before_action :require_current_classroom
  before_action :require_current_teacher
  before_action :require_allow_to_modify_prev_years, only: [:create, :update, :destroy]
  before_action :allow_teacher_modify_prev_years, only: [:create, :update, :create_batch]
  before_action :view_data, only: [:edit, :show]
  before_action :require_batch_layout_enabled, only: [:new_batch, :form_batch, :create_batch]

  def index
    set_options_by_user

    @conceptual_exam_batch_layout = conceptual_exam_batch_layout?
    @classroom = current_user_classroom
    @only_one_conceptual_avaliation = GeneralConfiguration.annual_conceptual_evaluation?

    if @classroom.present?
      all_steps = StepsFetcher.new(@classroom).steps
      @steps = @only_one_conceptual_avaliation ? Array(all_steps.first) : all_steps
      if @only_one_conceptual_avaliation && all_steps.present?
        @annual_period_start = all_steps.first.start_at
        @annual_period_end = all_steps.last.end_at
      end
    end

    authorize ConceptualExam.new(classroom_id: @classroom&.id, student_id: nil)

    return if @conceptual_exam_batch_layout

    load_classic_index_overview
  end

  def students_by_step
    set_options_by_user

    if conceptual_exam_batch_layout?
      redirect_to conceptual_exams_path and return
    end

    @classroom = current_user_classroom
    @only_one_conceptual_avaliation = GeneralConfiguration.annual_conceptual_evaluation?
    authorize ConceptualExam.new(classroom_id: @classroom&.id, student_id: nil)

    @step = resolve_students_by_step
    if @step.blank?
      redirect_to conceptual_exams_path, alert: t('conceptual_exams.students_by_step.step_not_found') and return
    end

    if @only_one_conceptual_avaliation
      all_steps = StepsFetcher.new(@classroom).steps
      @annual_period_start = all_steps.first&.start_at
      @annual_period_end = all_steps.last&.end_at
    end

    fetcher = step_overview_fetcher
    @student_rows = fetcher.student_rows_for_step(@step)
    @status_counts = fetcher.counts_for_rows(@student_rows)
    @step_overview = ConceptualExamStepOverviewFetcher::StepOverview.new(
      @step,
      @status_counts[:complete],
      @status_counts[:incomplete],
      @status_counts[:pending],
      @status_counts[:total],
      current_step_id_for_classroom.to_s == @step.id.to_s && !@only_one_conceptual_avaliation
    )
  end

  def new
    set_options_by_user
    discipline_score_types = (teacher_differentiated_discipline_score_types + teacher_discipline_score_types).uniq

    not_concept_score = discipline_score_types.none? { |discipline_score_type|
      discipline_score_type == ScoreTypes::CONCEPT || discipline_score_type == ScoreTypes::NUMERIC_AND_CONCEPT
    }

    if not_concept_score
      if current_user.current_role_is_admin_or_employee?
        redirect_to(
          conceptual_exams_path,
          alert: t('conceptual_exams.new.current_discipline_does_not_have_conceptual_exam')
        ) && return
      end

      flash.now[:alert] = t('conceptual_exams.new.current_discipline_does_not_have_conceptual_exam')
    end

    return if performed?

    @conceptual_exam = ConceptualExam.new(
      unity_id: current_unity.id,
      classroom_id: current_user_classroom.id,
      recorded_at: Date.current
    ).localized

    @conceptual_exam.assign_attributes(resource_params) if params[:conceptual_exam].present?
    apply_step_defaults_for_new

    if @conceptual_exam.step.present?
      redirect_unless_can_launch_in_step!(@conceptual_exam.step, conceptual_exams_path)
      return if performed?
    end

    authorize @conceptual_exam

    fetch_collections

    (@disciplines || []).each do |discipline|

      @conceptual_exam.conceptual_exam_values.build(
        conceptual_exam: @conceptual_exam,
        discipline: discipline
      )
    end

    mark_exempted_disciplines if @conceptual_exam.conceptual_exam_values.any?
    assign_remote_conceptual_concepts
  end

  def create
    begin
      set_options_by_user

      only_one_conceptual_avaliation = GeneralConfiguration.annual_conceptual_evaluation?

      if only_one_conceptual_avaliation
        enrollment_classroom = StudentEnrollmentClassroom.by_classroom(resource_params[:classroom_id]).by_student(resource_params[:student_id]).first
        step, record_at = annual_conceptual_entry(@classroom, enrollment_classroom.joined_at)
        if step.present?
          params[:conceptual_exam][:step_id] = step.id
          params[:conceptual_exam][:recorded_at] = record_at
        end
      else
        step = steps_fetcher(@classroom).step_by_id(resource_params[:step_id])
        record_at = resource_params[:recorded_at].to_date
      end

      @conceptual_exam = find_or_initialize_conceptual_exam

      authorize @conceptual_exam

      redirect_unless_can_launch_in_step!(step, conceptual_exams_path)
      return if performed?

      resource_params_changed = resource_params.merge!("step_id": step.id)
      resource_params_changed = resource_params_changed.merge!("step_number": step.step_number)
      resource_params_changed = resource_params_changed.merge!("recorded_at": record_at)

      @conceptual_exam.assign_attributes(resource_params_changed)
      @conceptual_exam.merge_conceptual_exam_values
      # @conceptual_exam.step_number = @conceptual_exam.step.try(:step_number)
      @conceptual_exam.teacher_id = current_teacher_id
      @conceptual_exam.current_user = current_user

      render :new and return unless @conceptual_exam.save!
      respond_to_save
    rescue ActiveRecord::RecordNotUnique
      Rails.logger.error("Ocorreu um erro ao salvar avaliação conceitual")
      retry
    rescue Exception => e
      Rails.logger.error(e.message)
      e.backtrace.each { |line| Rails.logger.error line }
    end
    return if performed?

    fetch_collections
    mark_not_existing_disciplines_as_invisible
    render :new
  end

  def update
    set_options_by_user
    @conceptual_exam = ConceptualExam.find(params[:id])
    @conceptual_exam.assign_attributes(resource_params)
    @conceptual_exam.teacher_id = current_teacher_id
    @conceptual_exam.current_user = current_user
    refresh_annual_conceptual_date(@conceptual_exam)

    redirect_unless_can_launch_in_step!(@conceptual_exam.step, conceptual_exams_path)
    return if performed?

    authorize @conceptual_exam

    if @conceptual_exam.save
      respond_to_save
    else
      set_options_by_user
      fetch_collections
      mark_not_existing_disciplines_as_invisible
      mark_persisted_disciplines_as_invisible if @conceptual_exam.conceptual_exam_values.any? { |value| value.new_record? }

      render :edit
    end
  end

  def destroy
    @conceptual_exam = ConceptualExam.find(params[:id]).localized
    @conceptual_exam.unity_id = @conceptual_exam.classroom.unity_id
    @classroom = @conceptual_exam.classroom
    @conceptual_exam.step_id = find_step_id
    @conceptual_exam.validation_type = :destroy

    allow_teacher_modify_prev_years

    authorize @conceptual_exam

    if @conceptual_exam.valid?
      ConceptualExamValue.by_conceptual_exam_id(@conceptual_exam.id)
                         .where(discipline_id: disciplines_with_assignment)
                         .destroy_all

      @conceptual_exam.destroy unless ConceptualExamValue.by_conceptual_exam_id(@conceptual_exam.id).any?
    end

    respond_with @conceptual_exam, location: after_destroy_location
  end

  def history
    @conceptual_exam = ConceptualExam.find(params[:id]).localized

    authorize @conceptual_exam

    respond_with @conceptual_exam
  end

  def exempted_disciplines
    classroom = Classroom.find(params[:classroom_id])
    step = steps_fetcher(classroom).step_by_id(params[:step_id])
    student_enrollments = student_enrollments(step.start_at, step.end_at, classroom)

    exempted_disciplines = student_enrollments.find do |item|
      item[:student_id] == params[:student_id].to_i
    end.try(:exempted_disciplines)

    if exempted_disciplines
      render json: exempted_disciplines.try(:by_step_number, step.to_number)
    else
      render json: nil, :status => 422
    end
  end

  def find_conceptual_exam_by_student
    render json: find_conceptual_exam.try(:id)
  end

  def find_step_number_by_classroom
    classroom = Classroom.find(params[:classroom_id])
    step_numbers = StepsFetcher.new(classroom)&.steps
    steps = step_numbers.map { |step| { id: step.id, description: step.to_s, start_at: step.start_at, end_at: step.end_at } }

    render json: steps.to_json
  end

  def new_batch
    set_options_by_user
    @batch_form = ConceptualExamBatchForm.new(
      unity_id: current_unity.id,
      classroom_id: current_user_classroom.id,
      teacher_id: current_teacher_id,
      current_user: current_user
    )
    authorize ConceptualExam.new(classroom_id: current_user_classroom.id, student_id: nil)
  end

  def form_batch
    @batch_form = ConceptualExamBatchForm.new(batch_form_params)
    @batch_form.teacher_id = current_teacher_id
    @batch_form.current_user = current_user

    unless @batch_form.valid?
      set_options_by_user
      flash.now[:alert] = @batch_form.errors.full_messages.join('; ')
      return render :new_batch
    end

    @classroom = @batch_form.classroom
    @step = @batch_form.step
    @only_one_conceptual_avaliation = GeneralConfiguration.annual_conceptual_evaluation?
    all_steps = steps_fetcher(@classroom).steps

    if @only_one_conceptual_avaliation
      @step = all_steps.first || @step
      @batch_form.step_id = @step.id if @step
      @annual_period_start = all_steps.first&.start_at
      @annual_period_end = all_steps.last&.end_at
      @recorded_at = batch_last_date_of_step(all_steps.last || @step)
    else
      @recorded_at = batch_last_date_of_step(@step)
    end
    @batch_form.recorded_at = @recorded_at

    redirect_unless_can_launch_in_step!(@step, conceptual_exams_path)
    return if performed?

    enrollment_start = @only_one_conceptual_avaliation ? @annual_period_start : @step.start_at
    enrollment_end = @only_one_conceptual_avaliation ? @annual_period_end : @step.end_at
    @student_enrollments = batch_student_enrollments(@classroom, enrollment_start, enrollment_end)
    student_ids = @student_enrollments.map(&:student_id).uniq
    @students = Student.where(id: student_ids).ordered

    @existing_by_student = batch_existing_conceptual_exams(@classroom, @step, student_ids)
    @disciplines_by_student = batch_disciplines_by_student(@classroom, @students, @step)
    @all_discipline_ids = @disciplines_by_student.values.flatten.uniq
    @disciplines = Discipline.where(id: @all_discipline_ids).includes(:knowledge_area)
    @disciplines = @disciplines.to_a.sort_by { |d| [d.knowledge_area&.sequence.to_i, d.knowledge_area&.description.to_s, d.sequence.to_i, d.description] }

    @exempted_by_student = batch_exempted_by_student(@student_enrollments, @step)
    assign_batch_remote_concepts

    authorize ConceptualExam.new(classroom_id: @classroom.id, student_id: @students.first&.id)
    render :form_batch
  end

  def create_batch
    set_options_by_user
    @batch_form = ConceptualExamBatchForm.new(create_batch_params)
    @batch_form.teacher_id = current_teacher_id
    @batch_form.current_user = current_user

    unless @batch_form.valid?
      return redirect_to new_batch_conceptual_exams_path, alert: @batch_form.errors.full_messages.join('; ')
    end

    @classroom = @batch_form.classroom
    @step = @batch_form.step
    only_one = GeneralConfiguration.annual_conceptual_evaluation?

    if only_one
      @step = steps_fetcher(@classroom).steps.first || @step
      @batch_form.step_id = @step.id if @step
    end

    redirect_unless_can_launch_in_step!(@step, conceptual_exams_path)
    return if performed?

    base_record_at = batch_valid_recorded_at(@step, @batch_form.recorded_at.to_date, @classroom)
    base_record_at = batch_last_date_of_step(@step) if base_record_at.blank?
    school_calendar = SchoolCalendar.find_by(unity_id: @classroom.unity_id, year: @classroom.year)
    allowed_discipline_ids = batch_allowed_discipline_ids(@classroom, school_calendar, @step)
    saved = 0
    errors = []

    (@batch_form.students || {}).each do |student_id_str, disciplines_hash|
      begin
        student_id = student_id_str.to_i
        next if student_id.zero?

        values_by_discipline = (disciplines_hash || {}).reject { |_d, v| v.blank? }
        next if values_by_discipline.empty?

        # No modo anual, cada aluno fica na etapa em que entrou, no último dia letivo.
        # Entrada anterior à 1ª etapa usa a 1ª etapa.
        step = @step
        record_at = base_record_at

        if only_one
          enrollment = StudentEnrollmentClassroom.by_classroom(@classroom.id).by_student(student_id).first
          if enrollment
            entry_step, entry_date = annual_conceptual_entry(@classroom, enrollment.joined_at)
            if entry_step.present? && entry_date.present?
              step = entry_step
              record_at = entry_date
            end
          end
        end

        next if step.blank?

        values_by_discipline = filter_batch_values_by_teacher_disciplines(
          values_by_discipline, allowed_discipline_ids
        )
        next if values_by_discipline.empty?

        conceptual_exam = find_batch_conceptual_exam(@classroom, student_id, step)
        conceptual_exam ||= ConceptualExam.new(
          classroom_id: @classroom.id,
          student_id: student_id,
          recorded_at: record_at
        )
        conceptual_exam.unity_id = @classroom.unity_id
        conceptual_exam.step_id = step.id
        conceptual_exam.step_number = step.step_number
        conceptual_exam.recorded_at = record_at
        conceptual_exam.teacher_id = current_teacher_id
        conceptual_exam.current_user = current_user

        # Exame que já tem disciplinas: não carrega a associação, para não regravar
        # conceito de outro professor. Exame novo, ou já salvo sem nenhuma disciplina,
        # precisa das disciplinas desta professora em memória — senão a validação
        # "pelo menos 1 disciplina" barra o aluno antes de gravar os conceitos.
        prepare_batch_conceptual_exam_values(
          conceptual_exam, values_by_discipline, allowed_discipline_ids
        )

        authorize conceptual_exam

        ConceptualExam.transaction do
          unless conceptual_exam.save
            errors << "#{Student.find_by(id: student_id)&.name}: #{conceptual_exam.errors.full_messages.join(', ')}"
            raise ActiveRecord::Rollback
          end

          persist_batch_conceptual_exam_values!(
            conceptual_exam, values_by_discipline, allowed_discipline_ids
          )
          saved += 1
        end
      rescue ActiveRecord::RecordNotUnique
        retry
      rescue ActiveRecord::RecordInvalid => e
        errors << "#{Student.find_by(id: student_id)&.name}: #{e.record.errors.full_messages.join(', ')}"
      end
    end

    if errors.any?
      flash[:alert] = "Salvos: #{saved}. Erros: #{errors.join('; ')}"
    elsif saved.zero?
      flash[:alert] = I18n.t('conceptual_exams.create_batch.none_saved')
    else
      flash[:notice] = I18n.t('conceptual_exams.create_batch.saved', count: saved)
    end
    redirect_to conceptual_exams_path
  end

  def fetch_score_type
    return if params[:classroom_id].blank?

    classroom = Classroom.find(params[:classroom_id])

    discipline_score_types = (teacher_differentiated_discipline_score_types(classroom) +
    teacher_discipline_score_types(classroom)).uniq

    not_concept_score = discipline_score_types.none? { |discipline_score_type|
      discipline_score_type.eql?(ScoreTypes::CONCEPT)
    }

    render json: not_concept_score
  end

  def fetch_period
    return if params[:classroom_id].blank?

    render json: TeacherPeriodFetcher.new(
                    current_teacher.id,
                    params[:classroom_id],
                    current_user_discipline
                  ).teacher_period
  end

  private

  def view_data
    @conceptual_exam = ConceptualExam.find(params[:id]).localized
    @conceptual_exam.unity_id = @conceptual_exam.classroom.unity_id
    @classroom = @conceptual_exam.classroom
    @conceptual_exam.step_id = find_step_id
    refresh_annual_conceptual_date(@conceptual_exam) if action_name == 'edit'

    authorize @conceptual_exam
    set_options_by_user
    fetch_collections
    add_missing_disciplines
    mark_not_existing_disciplines_as_invisible
    mark_exempted_disciplines
    assign_remote_conceptual_concepts
  end

  def resource_params
    permitted = params.require(:conceptual_exam).permit(
      :unity_id,
      :classroom_id,
      :recorded_at,
      :student_id,
      :step_id,
      conceptual_exam_values_attributes: [
        :id,
        :discipline_id,
        :value,
        :exempted_discipline,
        :_destroy
      ]
    )

    filter_nested_values_to_teacher_disciplines(permitted)
  end

  def filter_nested_values_to_teacher_disciplines(permitted)
    attributes = permitted[:conceptual_exam_values_attributes]
    return permitted if attributes.blank?

    allowed = teacher_discipline_ids_for_classroom(
      permitted[:classroom_id].presence || @conceptual_exam&.classroom_id
    )

    keep = lambda do |attrs|
      attrs = attrs.respond_to?(:to_unsafe_h) ? attrs.to_unsafe_h : attrs.to_h
      attrs = attrs.with_indifferent_access
      discipline_id = attrs[:discipline_id].presence
      if discipline_id.blank? && attrs[:id].present?
        discipline_id = ConceptualExamValue.where(id: attrs[:id]).limit(1).pluck(:discipline_id).first
      end
      allowed.include?(discipline_id.to_i)
    end

    permitted[:conceptual_exam_values_attributes] =
      if attributes.respond_to?(:each_pair) && !attributes.is_a?(Array)
        attributes.each_with_object({}) do |(key, attrs), memo|
          memo[key] = attrs if keep.call(attrs)
        end
      else
        Array(attributes).select { |attrs| keep.call(attrs) }
      end

    permitted
  end

  def teacher_discipline_ids_for_classroom(classroom_id)
    return [] if classroom_id.blank? || current_teacher_id.blank?

    TeacherDisciplineClassroom.by_classroom(classroom_id)
                              .by_teacher_id(current_teacher_id)
                              .by_year(current_school_calendar.year)
                              .pluck(:discipline_id)
                              .uniq
  end

  def find_step_id
    steps_fetcher(@classroom).step(@conceptual_exam.step_number).try(:id)
  end

  def find_step_by_date(date)
    step = steps_fetcher(@classroom).step_by_date(date)
    if step.blank?
      step = steps_fetcher(@classroom).steps.first
    end

    step
  end

  # Avaliação anual: último dia letivo da etapa em que o aluno entrou.
  # Se a entrada for anterior à 1ª etapa, usa a 1ª etapa.
  def annual_conceptual_entry(classroom, joined_at)
    return if classroom.blank? || joined_at.blank?

    fetcher = StepsFetcher.new(classroom)
    year_steps = fetcher.steps
    return if year_steps.blank?

    joined_on = joined_at.to_date
    first_step = year_steps.first
    step = if joined_on < first_step.start_at.to_date
             first_step
           else
             fetcher.step_by_date(joined_on) || first_step
           end

    [step, batch_last_date_of_step(step)]
  end

  # Na edição, a data acompanha o encerramento atual da etapa de entrada.
  def refresh_annual_conceptual_date(conceptual_exam)
    return unless GeneralConfiguration.annual_conceptual_evaluation?

    classroom = conceptual_exam.classroom
    return if classroom.blank? || conceptual_exam.student_id.blank?

    enrollment = StudentEnrollmentClassroom.by_classroom(classroom.id)
                                           .by_student(conceptual_exam.student_id)
                                           .first
    return if enrollment.blank? || enrollment.joined_at.blank?

    step, record_at = annual_conceptual_entry(classroom, enrollment.joined_at)
    return if step.blank? || record_at.blank?

    conceptual_exam.step_id = step.id
    conceptual_exam.step_number = step.step_number
    conceptual_exam.recorded_at = record_at
  end

  def find_conceptual_exam
    classroom = Classroom.find(resource_params[:classroom_id])

    ConceptualExam.by_classroom(resource_params[:classroom_id])
                  .by_student_id(resource_params[:student_id])
                  .by_step_id(classroom, resource_params[:step_id])
                  .first
  end

  def find_or_initialize_conceptual_exam
    conceptual_exam = find_conceptual_exam

    if conceptual_exam.blank?
      conceptual_exam = ConceptualExam.new(
        classroom_id: resource_params[:classroom_id],
        student_id: resource_params[:student_id],
        recorded_at: resource_params[:recorded_at],
        step_id: resource_params[:step_id]
      )
    end

    conceptual_exam
  end

  def add_missing_disciplines
    missing_disciplines.each do |missing_discipline|
      @conceptual_exam.conceptual_exam_values.build(
        conceptual_exam: @conceptual_exam,
        discipline: missing_discipline
      )
    end
  end

  def missing_disciplines
    missing_disciplines = []

    (@disciplines || []).each do |discipline|
      is_missing = @conceptual_exam.conceptual_exam_values.none? do |conceptual_exam_value|
        conceptual_exam_value.discipline.id == discipline.id
      end

      missing_disciplines << discipline if is_missing
    end

    missing_disciplines
  end

  def mark_not_existing_disciplines_as_invisible
    teacher_discipline_ids = disciplines_with_assignment

    @conceptual_exam.conceptual_exam_values.each do |conceptual_exam_value|
      discipline_exists = if @disciplines.present?
        @disciplines.any? { |discipline| conceptual_exam_value.discipline.id == discipline.id }
      else
        teacher_discipline_ids.include?(conceptual_exam_value.discipline_id)
      end

      conceptual_exam_value.mark_as_invisible unless discipline_exists
    end
  end

  def mark_persisted_disciplines_as_invisible
    return if @disciplines.blank?

    @conceptual_exam.conceptual_exam_values.each do |conceptual_exam_value|
      discipline_exists = @disciplines.any? do |discipline|
        conceptual_exam_value.new_record?
      end

      conceptual_exam_value.mark_as_invisible unless discipline_exists
    end
  end

  def mark_exempted_disciplines
    return if @conceptual_exam.recorded_at.blank? || @conceptual_exam.step.blank?

    @student_enrollments ||= student_enrollments(
      @conceptual_exam.step.start_at,
      @conceptual_exam.step.end_at,
      @conceptual_exam.classroom,
      current_user_discipline
    )

    if current_student_enrollment = @student_enrollments.find { |item| item[:student_id] == @conceptual_exam.student_id }
      exempted_disciplines = current_student_enrollment.exempted_disciplines

      @conceptual_exam.conceptual_exam_values.each do |conceptual_exam_value|
        conceptual_exam_value.exempted_discipline = student_exempted_from_discipline?(conceptual_exam_value.discipline_id, exempted_disciplines)
      end
    end
  end

  def disciplines_with_assignment
    teacher_discipline_ids_for_classroom(@conceptual_exam.classroom_id)
  end

  def fetch_collections
    if @conceptual_exam.step_id.present? && @conceptual_exam.student_id.present?
      fetch_unities_classrooms_disciplines_by_teacher
      fetch_students
    end
  end

  def fetch_unities_classrooms_disciplines_by_teacher
    return if @conceptual_exam.recorded_at.blank?

    fetcher = UnitiesClassroomsDisciplinesByTeacher.new(
      current_teacher.id,
      @conceptual_exam.classroom.unity_id,
      @conceptual_exam.classroom_id
    )
    fetcher.fetch!

    @disciplines = fetcher.disciplines
    @disciplines = @disciplines.by_score_type(ScoreTypes::CONCEPT, @conceptual_exam.try(:student_id)) if @disciplines.present?

    exempted_discipline_ids = ExemptedDisciplinesInStep.discipline_ids(
      @conceptual_exam.classroom_id,
      @conceptual_exam.step_number
    )

    @disciplines = @disciplines.not_grouper
    @disciplines = @disciplines.descriptor unless conceptual_exam_batch_layout?
    @disciplines = @disciplines.where.not(id: exempted_discipline_ids).where(id: disciplines_in_grade)
  end

  def disciplines_in_grade
    school_calendar = @conceptual_exam.school_calendar

    SchoolCalendarDisciplineGrade.where(
      school_calendar_id: school_calendar.id,
      grade_id: student_grade_id
    ).pluck(:discipline_id)
  end

  def student_grade_id
    ClassroomsGrade.by_student_id(@conceptual_exam.student_id)
                   .by_classroom_id(@conceptual_exam.classroom_id)
                   .first
                   .grade_id
  end

  def steps_fetcher(classroom)
    @steps_fetcher ||= StepsFetcher.new(classroom)
  end

  def student_enrollments(start_at, end_at, classroom = nil, discipline = current_user_discipline)
    classroom ||= @conceptual_exam.classroom
    @period = current_teacher_period(classroom) != Periods::FULL.to_i ? current_teacher_period(classroom) : nil

    ConceptualExamStudentEnrollments.new(
      classroom: classroom,
      discipline: discipline,
      start_at: start_at,
      end_at: end_at,
      period: @period
    ).student_enrollments
  end

  def fetch_students
    @students = []

    if @conceptual_exam.classroom.present? && @conceptual_exam.recorded_at.present? && @conceptual_exam.step.present?
      @student_enrollments ||= student_enrollments(
        @conceptual_exam.step.start_at,
        @conceptual_exam.step.end_at,
        @conceptual_exam.classroom
      )

      if @conceptual_exam.student_id.present? &&
        @student_enrollments.find { |enrollment| enrollment[:student_id] == @conceptual_exam.student_id }.blank?
        @student_enrollments << StudentEnrollment.by_student(@conceptual_exam.student_id).first
      end

      @student_ids = @student_enrollments.collect(&:student_id)

      @students = Student.where(id: @student_ids).ordered
    end
  end

  def respond_to_save
    if params[:commit] == 'Salvar'
      respond_with @conceptual_exam, location: after_save_location
    else
      respond_with_next_conceptual_exam
    end
  end

  def respond_with_next_conceptual_exam
    next_conceptual_exam = fetch_next_conceptual_exam

    if next_conceptual_exam.present?
      if next_conceptual_exam.new_record?
        respond_with(
          @conceptual_exam,
          location: new_conceptual_exam_path(
            conceptual_exam: next_conceptual_exam.attributes.merge(step_id: @conceptual_exam.step_id)
          )
        )
      else
        respond_with(
          @conceptual_exam,
          location: edit_conceptual_exam_path(next_conceptual_exam)
        )
      end
    else
      respond_with(
        @conceptual_exam,
        location: after_save_location
      )
    end
  end

  def after_save_location
    return conceptual_exams_path if conceptual_exam_batch_layout?

    step_id = @conceptual_exam.step_id.presence || find_step_id
    return conceptual_exams_path if step_id.blank?

    students_by_step_conceptual_exams_path(step_id: step_id)
  end

  def fetch_next_conceptual_exam
    next_student = fetch_next_student

    if next_student.present?
      next_conceptual_exam = ConceptualExam.find_or_initialize_by(
        classroom_id: @conceptual_exam.classroom_id,
        student_id: next_student.id,
        recorded_at: @conceptual_exam.recorded_at
      )
    end
  end

  def fetch_next_student
    @students = fetch_students

    if @students.present?
      next_student_index = @students.find_index(@conceptual_exam.student) + 1
      next_student_index = 0 if next_student_index == @students.length

      @students[next_student_index]
    end
  end

  def annual_conceptual_cutoff(classroom, step)
    return unless GeneralConfiguration.annual_conceptual_evaluation?

    steps = StepsFetcher.new(classroom).steps
    (steps.last && steps.last.end_at) || step.end_at
  end

  def assign_batch_remote_concepts
    @remote_concepts = {}
    @inactive_student_ids = []
    return if @students.blank? || @step.blank?

    concepts = ConceptualExams::IeducarConcepts.new(
      classroom: @classroom,
      step: @step,
      reference_date: @only_one_conceptual_avaliation ? @annual_period_end : nil
    )
    @inactive_student_ids = concepts.joined_after_ids(@students)
    @remote_concepts = concepts.sync_launch!(students: @students) do |student|
      exam = @existing_by_student[student.id]
      local_values = {}
      if exam.present?
        exam.conceptual_exam_values.each do |value|
          local_values[value.discipline_id] = value.value
        end
      end
      {
        discipline_ids: @disciplines_by_student[student.id] || [],
        local_values: local_values,
        exempted_ids: @exempted_by_student[student.id] || []
      }
    end
  end

  def assign_remote_conceptual_concepts
    @remote_concepts = {}
    @student_inactive_in_step = false
    exam = @conceptual_exam
    return if exam.blank? || exam.student.blank? || exam.classroom.blank? || exam.step.blank?

    classroom = exam.classroom
    student = exam.student
    discipline_ids = Array(@disciplines).map(&:id)
    discipline_ids = exam.conceptual_exam_values.map(&:discipline_id) if discipline_ids.blank?

    current = ConceptualExams::IeducarConcepts.new(
      classroom: classroom,
      step: exam.step,
      reference_date: annual_conceptual_cutoff(classroom, exam.step)
    )
    @student_inactive_in_step = current.joined_after_step?(student)
    @remote_concepts = current.sync_student(
      student: student,
      discipline_ids: discipline_ids,
      local_values: current.local_values(student)
    )

    # No formulário novo o JS recarrega as etapas anteriores. A consulta ao
    # i-Educar fica nesse AJAX para a página abrir sem esperar a escola de origem.
    return if action_name == 'new'

    ConceptualExams::IeducarConcepts.sync_previous_steps!(
      classroom: classroom,
      student: student,
      current_step: exam.step,
      discipline_ids: discipline_ids
    )
  end

  def old_values
    return {} unless @conceptual_exam.classroom.present? && @conceptual_exam.student.present? && @conceptual_exam.step.present?

    @old_values ||= OldStepsConceptualValuesFetcher.new(@conceptual_exam.classroom, @conceptual_exam.student, @conceptual_exam.step).fetch
  end
  helper_method :old_values

  def student_exempted_from_discipline?(discipline_id, exempted_disciplines)
    exempted_disciplines.by_discipline(discipline_id)
                        .by_step_number(@conceptual_exam.step_number)
                        .any?
  end

  def current_teacher_period(classroom = nil)
    classroom ||= @conceptual_exam.classroom

    TeacherPeriodFetcher.new(
      current_teacher.id,
      classroom.id,
      current_user.current_discipline_id
    ).teacher_period
  end

  def set_options_by_user
    @classroom ||= current_user_classroom
    # if current_user.current_role_is_admin_or_employee?
      # @classrooms ||= [current_user_classroom]
      # @disciplines ||= [current_user_discipline]
    # else
      fetch_linked_by_teacher
    # end
  end

  def apply_step_defaults_for_new
    return if @conceptual_exam.step_id.blank?

    classroom = @classroom || current_user_classroom
    step = StepsFetcher.new(classroom).step_by_id(@conceptual_exam.step_id)
    return if step.blank?

    @conceptual_exam.step_id = step.id
    last_date = batch_last_date_of_step(step)
    @conceptual_exam.recorded_at = last_date if last_date.present?
  end

  def load_classic_index_overview
    return if @classroom.blank? || @steps.blank?

    @step_overviews = step_overview_fetcher.overview_for_steps(
      @steps,
      current_step_id: current_step_id_for_classroom
    )
  end

  def step_overview_fetcher
    ConceptualExamStepOverviewFetcher.new(
      classroom: @classroom,
      teacher_id: current_teacher_id,
      discipline: current_user_discipline,
      annual: @only_one_conceptual_avaliation
    )
  end

  def current_step_id_for_classroom
    return if @classroom.blank? || @only_one_conceptual_avaliation

    StepsFetcher.new(@classroom).step_by_date(Date.current)&.id
  end

  def resolve_students_by_step
    return if @classroom.blank?

    steps = StepsFetcher.new(@classroom).steps
    return steps.first if @only_one_conceptual_avaliation

    StepsFetcher.new(@classroom).step_by_id(params[:step_id])
  end

  def after_destroy_location
    return conceptual_exams_path if conceptual_exam_batch_layout?

    step_id = @conceptual_exam.step_id.presence || find_step_id
    return conceptual_exams_path if step_id.blank?

    students_by_step_conceptual_exams_path(step_id: step_id)
  end

  def fetch_linked_by_teacher
    @fetch_linked_by_teacher ||= TeacherClassroomAndDisciplineFetcher.fetch!(current_teacher.id, current_unity, current_school_year)
    @classrooms = @fetch_linked_by_teacher[:classrooms].by_score_type(ScoreTypes::CONCEPT)
    @disciplines = @fetch_linked_by_teacher[:disciplines].by_score_type(ScoreTypes::CONCEPT)
  end

  def allow_teacher_modify_prev_years
    # create/update usam conceptual_exam; create_batch usa conceptual_exam_batch
    nested_params = params[:conceptual_exam].presence || params[:conceptual_exam_batch]
    @classroom ||= Classroom.find((nested_params || {})[:classroom_id])
    start_date = current_year_steps.first.start_date_for_posting
    end_date = current_year_steps.last.end_date_for_posting

    return if (start_date..end_date).cover?(Date.current)
    return if current_school_calendar&.opened_year && !GeneralConfiguration.block_modifications_after_last_step_ended?

    flash[:alert] = t('errors.general.not_allowed_to_modify_prev_years')
    redirect_to root_path
  end


  def current_year_steps
    @current_year_steps ||= begin
      steps = steps_fetcher(@classroom).steps if @classroom.present?
      year = current_school_year || current_school_calendar.year
      steps ||= SchoolCalendar.find_by(unity_id: current_unity.id, year: year).steps
      steps
    end
  end

  def conceptual_exam_batch_layout?
    GeneralConfiguration.conceptual_exam_batch_layout?
  end

  def require_batch_layout_enabled
    return if conceptual_exam_batch_layout?

    redirect_to conceptual_exams_path, alert: t('conceptual_exams.batch.not_available')
  end

  def batch_form_params
    params.fetch(:conceptual_exam_batch, {}).permit(:unity_id, :classroom_id, :step_id)
  end

  def create_batch_params
    p = params.require(:conceptual_exam_batch).permit(:unity_id, :classroom_id, :step_id, :recorded_at)
    # Strong Parameters não permite hashes aninhados com chaves dinâmicas (student_id => { discipline_id => value }).
    # Precisamos permitir o subtree students explicitamente.
    if params[:conceptual_exam_batch][:students].present?
      p[:students] = params[:conceptual_exam_batch][:students].permit!.to_h
    end
    p[:recorded_at] = p[:recorded_at].to_date if p[:recorded_at].present?
    p
  end

  # Última data da etapa (último dia letivo quando disponível, senão end_at).
  def batch_last_date_of_step(step)
    return nil if step.blank?

    if step.respond_to?(:school_day_dates) && step.school_day_dates.present?
      step.school_day_dates.last
    elsif step.respond_to?(:school_calendar_step_day?) && step.respond_to?(:start_at) && step.respond_to?(:end_at)
      range = (step.start_at.to_date..step.end_at.to_date).to_a
      range.reverse.find { |d| step.school_calendar_step_day?(d) } || step.end_at.to_date
    else
      step.end_at.to_date
    end
  end

  def batch_student_enrollments(classroom, start_at, end_at = nil)
    # Aceita step (legado) ou intervalo de datas (modo anual cobre o ano letivo inteiro).
    if end_at.nil? && start_at.respond_to?(:start_at)
      step = start_at
      start_at = step.start_at
      end_at = step.end_at
    end

    ConceptualExamStudentEnrollments.new(
      classroom: classroom,
      discipline: current_user_discipline,
      start_at: start_at,
      end_at: end_at
    ).student_enrollments
  end

  def batch_discipline_ids_global(classroom, school_calendar, step)
    year = school_calendar.year
    teacher_discipline_ids = TeacherDisciplineClassroom
      .by_classroom(classroom.id)
      .by_teacher_id(current_teacher_id)
      .by_year(year)
      .pluck(:discipline_id)
      .uniq

    return [] if teacher_discipline_ids.blank?

    step_number = step.respond_to?(:to_number) ? step.to_number : step.step_number
    exempted_discipline_ids = ExemptedDisciplinesInStep.discipline_ids(classroom.id, step_number)
    # O tipo de nota do componente da série vem em teacher_discipline_classrooms.score_type.
    # Discipline.by_score_type olha a regra da turma e deixa de fora componente conceitual
    # quando a regra de avaliação é numérica.
    concept_from_component = TeacherDisciplineClassroom
      .by_classroom(classroom.id)
      .by_teacher_id(current_teacher_id)
      .by_year(year)
      .by_score_type(ScoreTypes::CONCEPT)
      .pluck(:discipline_id)
    concept_from_exam_rule = Discipline.by_score_type(ScoreTypes::CONCEPT)
      .where(id: teacher_discipline_ids)
      .pluck(:id)
    concept_discipline_ids = (concept_from_component | concept_from_exam_rule).uniq

    discipline_scope = Discipline.not_grouper.where(id: concept_discipline_ids)
    discipline_scope = discipline_scope.descriptor unless conceptual_exam_batch_layout?

    discipline_scope
      .where.not(id: exempted_discipline_ids)
      .pluck(:id)
  end

  def batch_disciplines_by_student(classroom, students, step)
    school_calendar = SchoolCalendar.find_by(unity_id: classroom.unity_id, year: classroom.year)
    return {} if school_calendar.blank?

    # Não inclui disciplinas persistidas de outros professores no mesmo exame.
    discipline_ids_global = batch_discipline_ids_global(classroom, school_calendar, step)

    # A série do componente já vem no vínculo do professor. O calendário escolar
    # (school_calendar_discipline_grades) pode não ter o componente conceitual
    # e, no cruzamento, apagava todas as colunas.
    links_by_grade = TeacherDisciplineClassroom
      .by_classroom(classroom.id)
      .by_teacher_id(current_teacher_id)
      .by_year(school_calendar.year)
      .where(discipline_id: discipline_ids_global)
      .pluck(:grade_id, :discipline_id)
      .each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(grade_id, discipline_id), hash|
        hash[grade_id] << discipline_id
      end

    result = {}
    students.each do |student|
      cg = ClassroomsGrade.by_student_id(student.id).by_classroom_id(classroom.id).first
      next if cg.blank?

      result[student.id] = links_by_grade[cg.grade_id].uniq
    end
    result
  end

  def batch_allowed_discipline_ids(classroom, school_calendar, step)
    return [] if classroom.blank? || school_calendar.blank? || step.blank?

    batch_discipline_ids_global(classroom, school_calendar, step).map(&:to_i)
  end

  def filter_batch_values_by_teacher_disciplines(values_by_discipline, allowed_discipline_ids)
    allowed = Array(allowed_discipline_ids).map(&:to_i)
    values_by_discipline.select { |discipline_id, _| allowed.include?(discipline_id.to_i) }
  end

  def batch_exempted_by_student(student_enrollments, step)
    result = {}
    step_number = step.respond_to?(:to_number) ? step.to_number : step.step_number
    student_enrollments.each do |enrollment|
      exempted = enrollment.exempted_disciplines&.by_step_number(step_number)
      result[enrollment.student_id] = exempted ? exempted.pluck(:discipline_id) : []
    end
    result
  end

  def find_batch_conceptual_exam(classroom, student_id, step)
    scope = ConceptualExam.by_classroom(classroom.id).by_student_id(student_id)

    by_step = scope.by_step_number(step.step_number)
                   .order(updated_at: :desc)
                   .first
    return by_step if by_step.present?

    # Modo anual: pode haver lançamento salvo em outra etapa (bug antigo); reutiliza o mais recente.
    return unless GeneralConfiguration.annual_conceptual_evaluation?

    scope.order(updated_at: :desc).first
  end

  def batch_existing_conceptual_exams(classroom, step, student_ids)
    scope = ConceptualExam.by_classroom(classroom.id).where(student_id: student_ids)

    unless GeneralConfiguration.annual_conceptual_evaluation?
      scope = scope.by_step_number(step.step_number)
    end

    # index_by mantém o último; ordenar por updated_at garante o mais recente.
    scope.includes(:conceptual_exam_values)
         .order(:student_id, updated_at: :asc)
         .index_by(&:student_id)
  end

  # Retorna uma data que seja dia letivo da etapa (para passar na validação do ConceptualExam).
  def batch_valid_recorded_at(step, date, classroom)
    return date if date.blank? || step.blank?

    date = date.to_date
    if step.respond_to?(:school_calendar_step_day?) && step.school_calendar_step_day?(date)
      return date
    end
    step.respond_to?(:first_school_calendar_date) ? step.first_school_calendar_date : date
  end

  def prepare_batch_conceptual_exam_values(conceptual_exam, values_by_discipline, allowed_discipline_ids)
    if conceptual_exam.new_record?
      build_batch_conceptual_exam_values(conceptual_exam, values_by_discipline, allowed_discipline_ids)
      return
    end

    if ConceptualExamValue.where(conceptual_exam_id: conceptual_exam.id).exists?
      conceptual_exam.association(:conceptual_exam_values).reset
      return
    end

    association = conceptual_exam.association(:conceptual_exam_values)
    # Sem disciplina gravada, a validação enxerga a coleção vazia e recusa o aluno.
    # loaded! impede o Rails 5 de substituir, no save, os conceitos montados agora.
    association.reset
    association.loaded!
    build_batch_conceptual_exam_values(conceptual_exam, values_by_discipline, allowed_discipline_ids)
  end

  def build_batch_conceptual_exam_values(conceptual_exam, values_by_discipline, allowed_discipline_ids)
    allowed = Array(allowed_discipline_ids).map(&:to_i)

    values_by_discipline.each do |discipline_id, value|
      discipline_id = discipline_id.to_i
      next unless allowed.include?(discipline_id)
      next if value.blank?

      existing_value = conceptual_exam.conceptual_exam_values.find { |v| v.discipline_id == discipline_id }

      if existing_value
        existing_value.value = value
      else
        conceptual_exam.conceptual_exam_values.build(
          discipline_id: discipline_id,
          value: value
        )
      end
    end
  end

  def persist_batch_conceptual_exam_values!(conceptual_exam, values_by_discipline, allowed_discipline_ids)
    allowed = Array(allowed_discipline_ids).map(&:to_i)

    values_by_discipline.each do |discipline_id, value|
      discipline_id = discipline_id.to_i
      next unless allowed.include?(discipline_id)
      next if value.blank?

      conceptual_exam_value = ConceptualExamValue.find_or_initialize_by(
        conceptual_exam_id: conceptual_exam.id,
        discipline_id: discipline_id
      )
      conceptual_exam_value.value = value
      conceptual_exam_value.save!
    end
  end
end
