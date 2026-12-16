class DisciplineContentRecordsController < ApplicationController
  include LessonsBoardAvailability
  include AeeContentRecordSupport

  has_scope :page, default: 1
  has_scope :per, default: 10

  before_action :require_current_classroom, only: [:index, :new, :edit, :create, :update, :student_data, :entry_type_status]
  before_action :require_current_teacher
  before_action :require_current_classroom, only: [:index, :new, :create, :edit, :update, :student_data, :entry_type_status]
  before_action :require_allow_to_modify_prev_years, only: [:create, :update, :destroy, :clone]
  before_action :set_number_of_classes, only: [:new, :create, :edit, :update, :show]
  before_action :set_allow_class_number, only: [:index, :new, :create, :edit, :update, :show]

  def check_teacher_absence
    record_date = parse_record_date(params[:record_date])
    classroom_id = params[:classroom_id].presence || current_user_classroom&.id
    discipline_id = params[:discipline_id].presence
    class_number = params[:class_number].presence

    blocked = if record_date.blank? || classroom_id.blank?
                false
              else
                classroom = Classroom.find_by(id: classroom_id)
                cr = ContentRecord.new(record_date: record_date, classroom_id: classroom_id)
                cr.classroom = classroom
                dcr = DisciplineContentRecord.new(discipline_id: discipline_id, class_number: class_number)
                dcr.content_record = cr
                teacher_absence_blocks_content_record?(dcr, class_number.present? ? [class_number] : nil) ||
                  optional_holiday_blocks_content_record?(dcr)
              end

    message = if blocked && classroom_id.present? && record_date.present?
                classroom = Classroom.find_by(id: classroom_id)
                if classroom.present? && optional_holiday_blocks_frequency?(classroom: classroom, date: record_date, period: classroom.period)
                  optional_holiday_content_block_message(classroom, record_date)
                else
                  I18n.t('discipline_content_records.create.blocked_by_teacher_absence')
                end
              end

    render json: { blocked: blocked, message: message }
  end

  def disciplines_for_record_date
    classroom_id = params[:classroom_id].presence || current_user_classroom&.id
    record_date = parse_lessons_board_date(params[:record_date])

    if classroom_id.blank? || record_date.blank?
      render json: { disciplines: [], message: nil }
      return
    end

    authorize DisciplineContentRecord.new, :new?

    classroom = Classroom.find_by(id: classroom_id)
    if classroom.blank?
      render json: { disciplines: [], message: nil }
      return
    end

    result = build_disciplines_for_content_record_result(
      classroom: classroom,
      record_date: record_date
    )

    render json: {
      disciplines: result[:disciplines].map { |d| { id: d.id, description: d.description } },
      message: result[:message],
      makeup: optional_holiday_make_up_on_date?(
        classroom: classroom,
        date: record_date,
        period: classroom.period
      )
    }
  end

  def find_existing
    authorize DisciplineContentRecord.new, :new?

    classroom_id = params[:classroom_id].presence || current_user_classroom&.id
    record_date = parse_lessons_board_date(params[:record_date])
    discipline_id = params[:discipline_id].presence
    student_id = params[:student_id].presence
    class_number = params[:class_number].presence

    if classroom_id.blank? || record_date.blank? || discipline_id.blank?
      render json: { id: nil }
      return
    end

    query = DisciplineContentRecord
            .by_classroom_id(classroom_id)
            .by_date(record_date)
            .by_discipline_id(discipline_id)
            .by_student_id(student_id)

    # Filtra por class_number só quando a config exige; senão tenta com filtro e cai sem ele
    # (a frequência envia a quantidade de aulas do dia, que pode diferir do valor salvo).
    records = if class_number.present? && allow_class_number?
                query.by_class_number(class_number).includes(:content_record).to_a
              elsif class_number.present?
                with_class = query.by_class_number(class_number).includes(:content_record).to_a
                with_class.presence || query.includes(:content_record).to_a
              else
                query.includes(:content_record).to_a
              end

    teacher_records = records.select { |record| record.content_record.teacher_id == current_teacher.id }
    candidates = teacher_records.presence || records

    render json: { id: candidates.first&.id }
  end

  def entry_type_status
    authorize DisciplineContentRecord.new, :new?

    classroom_id = params[:classroom_id].presence || current_user_classroom&.id
    record_date = parse_lessons_board_date(params[:record_date])
    discipline_id = params[:discipline_id].presence
    student_id = params[:student_id].presence

    if classroom_id.blank? || record_date.blank? || discipline_id.blank? || current_teacher.blank?
      render json: {
        existing_count: 0,
        makeup: false,
        extra_activity: GeneralConfiguration.allow_extra_activity_on_content_records?,
        blocked: false,
        existing_id: nil
      }
      return
    end

    query = DisciplineContentRecord
            .by_teacher_id(current_teacher.id)
            .by_classroom_id(classroom_id)
            .by_date(record_date)
            .by_discipline_id(discipline_id)
            .by_student_id(student_id)

    existing = query.order(:id).to_a
    classroom = Classroom.find_by(id: classroom_id)
    content_record = ContentRecord.new(
      teacher_id: current_teacher.id,
      classroom_id: classroom_id,
      record_date: record_date
    )
    content_record.classroom = classroom

    render json: {
      existing_count: existing.size,
      makeup: classroom.present? && content_record.make_up_on_date?(discipline_id: discipline_id),
      extra_activity: GeneralConfiguration.allow_extra_activity_on_content_records?,
      blocked: existing.size >= 2,
      existing_id: existing.first&.id
    }
  end

  def index
    params[:filter] ||= {}
    author_type = PlansAuthors::ALL.to_s if params[:filter].empty?
    author_type ||= (params[:filter] || []).delete(:by_author)
    
    @classrooms ||= [current_user_classroom]
    @disciplines ||= [current_user_discipline]
    
    fetch_discipline_content_records_by_user

    if author_type.present?
      @discipline_content_records = @discipline_content_records.by_author(author_type, current_teacher.id)
      params[:filter][:by_author] = author_type
    end

    authorize @discipline_content_records
  end

  def show
    @discipline_content_record = DisciplineContentRecord.find(params[:id]).localized

    authorize @discipline_content_record
  end

  def new
    set_options_by_user

    @discipline_content_record = DisciplineContentRecord.new.localized

    # verifica se o usuário passou o parametro da disciplina na URL. Normalmente usado em modal
    if params[:discipline_id].present?
      @discipline_content_record.discipline_id = params[:discipline_id]
    else
      @discipline_content_record.discipline_id = current_user.current_discipline_id
    end

    @discipline_content_record.content_record ||= ContentRecord.new

    if params[:recorded_at].present?
      record_date = parse_lessons_board_date(params[:recorded_at]) || Time.zone.now
    else
      record_date = Time.zone.now
    end

    @discipline_content_record.build_content_record(
      record_date: record_date,
      unity_id: current_unity.id,
      classroom_id: current_user_classroom.id,
      student_id: params[:student_id]
    )

    if params[:class_number].present?
      @class_number_qtd = params[:class_number]
    else
      qtd = LessonBoardsFetcher.new(current_user).count_lessons_including_make_up(
        current_user_classroom.id,
        @discipline_content_record.discipline_id,
        @discipline_content_record.content_record.record_date
      )

      @class_number_qtd = qtd || 0
    end
 
    @class_numbers = []

    @teacher_absence_blocks_date = teacher_absence_blocks_content_record?(@discipline_content_record) ||
                                   optional_holiday_blocks_content_record?(@discipline_content_record)

    if params[:modal] != 'true'
      availability = build_disciplines_for_content_record_result(
        classroom: current_user_classroom,
        record_date: record_date.to_date
      )
      @disciplines = availability[:disciplines]
      @record_date_message = availability[:message]

      if params[:discipline_id].blank? && @disciplines.present?
        available_discipline_ids = @disciplines.map(&:id)
        unless available_discipline_ids.include?(@discipline_content_record.discipline_id)
          @discipline_content_record.discipline_id = @disciplines.first.id
        end
      end
    end

    authorize @discipline_content_record
  end

  def create
    @discipline_content_record = DisciplineContentRecord.new(resource_params)
    @discipline_content_record.content_record.teacher = current_teacher
    # Remove qualquer conteúdo que possa ter sido processado automaticamente pelo accepts_nested_attributes_for
    # Para objetos não persistidos, precisamos remover da memória
    @discipline_content_record.content_record.content_records_contents.each(&:mark_for_destruction) if @discipline_content_record.content_record.content_records_contents.loaded?
    @discipline_content_record.content_record.objectives_content_records.each(&:mark_for_destruction) if @discipline_content_record.content_record.objectives_content_records.loaded?
    # Define os IDs manualmente (isso substitui qualquer conteúdo existente)
    @discipline_content_record.content_record.content_ids = content_ids
    @discipline_content_record.content_record.objective_ids = objective_ids
    @discipline_content_record.content_record.origin = OriginTypes::WEB
    @discipline_content_record.content_record.creator_type = 'discipline_content_record'
    @discipline_content_record.content_record.teacher = current_teacher
    @discipline_content_record.teacher_id = current_teacher_id
    
    authorize @discipline_content_record

    if teacher_absence_blocks_content_record?(@discipline_content_record)
      set_options_by_user
      flash.now[:alert] = I18n.t('discipline_content_records.create.blocked_by_teacher_absence')
      return render :new
    end

    if (alert = optional_holiday_content_alert(@discipline_content_record))
      set_options_by_user
      flash.now[:alert] = alert
      return render :new
    end

    @class_numbers = resource_params[:class_number]
    
    if @class_numbers.present? && @class_numbers.size > 0
      return render_content_with_multiple_class_numbers
    end

    # Usa transação para garantir atomicidade e evitar condições de corrida
    saved = false
    begin
      ActiveRecord::Base.transaction do
        # Valida antes de salvar para capturar erros
        unless @discipline_content_record.valid?
          Rails.logger.error "=== Erros de validação antes do save: #{@discipline_content_record.errors.full_messages.inspect} ==="
          Rails.logger.error "=== Content Record errors: #{@discipline_content_record.content_record.errors.full_messages.inspect} ==="
          raise ActiveRecord::RecordInvalid.new(@discipline_content_record) unless @discipline_content_record.errors.empty?
        end

        saved = @discipline_content_record.save
        
        # Verifica se realmente foi salvo
        unless saved && @discipline_content_record.persisted?
          Rails.logger.error "=== Save falhou ou registro não foi persistido ==="
          Rails.logger.error "=== Erros: #{@discipline_content_record.errors.full_messages.inspect} ==="
          Rails.logger.error "=== Content Record errors: #{@discipline_content_record.content_record.errors.full_messages.inspect} ==="
          raise ActiveRecord::RecordInvalid.new(@discipline_content_record)
        end

        # Valida class_numbers dentro da transação
        unless validate_class_numbers
          Rails.logger.error "=== validate_class_numbers falhou ==="
          raise ActiveRecord::RecordInvalid.new(@discipline_content_record)
        end

      end
    rescue ActiveRecord::RecordInvalid => e
      Rails.logger.error "=== Exceção ao salvar: #{e.message} ==="
      saved = false
    rescue => e
      Rails.logger.error "=== Erro inesperado ao salvar: #{e.class} - #{e.message} ==="
      Rails.logger.error e.backtrace.join("\n")
      saved = false
    end

    if saved
      if params[:modal] == 'true'
        render html: "<script>window.parent.postMessage({ action: 'closeContentModalAndReload' }, '*');</script>".html_safe, layout: false
      else
        set_current_discipline_id(resource_params[:discipline_id])
        
        respond_with @discipline_content_record, location: discipline_content_records_path
      end
    else
      error_messages = @discipline_content_record.errors.full_messages
      content_record_errors = @discipline_content_record.content_record.errors.full_messages
      
      Rails.logger.error "=== Falha ao salvar registro ==="
      Rails.logger.error "=== DisciplineContentRecord errors: #{error_messages.inspect} ==="
      Rails.logger.error "=== ContentRecord errors: #{content_record_errors.inspect} ==="
      
      # Adiciona mensagem de erro ao flash se houver erros
      all_errors = (error_messages + content_record_errors).compact
      if all_errors.any?
        flash.now[:alert] = all_errors.join(', ')
      else
        flash.now[:alert] = 'Não foi possível salvar o registro. Por favor, tente novamente.'
      end
      
      set_options_by_user

      render :new
    end
  end

  def edit
    set_options_by_user

    @discipline_content_record = DisciplineContentRecord.find(params[:id]).localized

    qtd = LessonBoardsFetcher.new(current_user).count_lessons_including_make_up(
        current_user_classroom.id,
        @discipline_content_record.discipline_id,
        @discipline_content_record.content_record.record_date
    )

    if @discipline_content_record[:class_number].present?
      @class_number_qtd = @discipline_content_record[:class_number]
    else      
      @class_number_qtd = qtd || 0
    end

    @teacher_absence_blocks_date = teacher_absence_blocks_content_record?(@discipline_content_record) ||
                                   optional_holiday_blocks_content_record?(@discipline_content_record)
 
    authorize @discipline_content_record
  end

  def update
    @discipline_content_record = DisciplineContentRecord.find(params[:id])
    @discipline_content_record.assign_attributes(resource_params)
    assign_content_and_objective_ids(@discipline_content_record.content_record)
    @discipline_content_record.content_record.teacher = current_teacher
    @discipline_content_record.content_record.origin = OriginTypes::WEB
    @discipline_content_record.teacher_id = current_teacher_id
    @discipline_content_record.current_user = current_user
    @discipline_content_record.content_record.creator_type = 'discipline_content_record'
    
    authorize @discipline_content_record

    if teacher_absence_blocks_content_record?(@discipline_content_record)
      set_options_by_user
      flash.now[:alert] = I18n.t('discipline_content_records.update.blocked_by_teacher_absence')
      return render :edit
    end

    if optional_holiday_blocks_content_record?(@discipline_content_record)
      set_options_by_user
      flash.now[:alert] = I18n.t('discipline_content_records.update.blocked_by_optional_holiday')
      return render :edit
    end

    if optional_holiday_content_already_recorded?(@discipline_content_record)
      set_options_by_user
      flash.now[:alert] = I18n.t('discipline_content_records.create.optional_holiday_already_recorded')
      return render :edit
    end

    if @discipline_content_record.save
      if params[:modal] == 'true'
        render html: "<script>window.parent.postMessage({ action: 'closeContentModalAndReload' }, '*');</script>".html_safe, layout: false
      else
        respond_with @discipline_content_record, location: discipline_content_records_path
      end
    else
      Rails.logger.error @discipline_content_record.errors.full_messages

      set_options_by_user

      render :edit
    end
  end

  def destroy
    @discipline_content_record = DisciplineContentRecord.find(params[:id]).localized

    authorize @discipline_content_record

    @discipline_content_record.destroy

    respond_with @discipline_content_record, location: discipline_content_records_path
  end

  def history
    @discipline_content_record = DisciplineContentRecord.find(params[:id])

    authorize @discipline_content_record

    respond_with @discipline_content_record
  end

  def clone
    @form = DisciplineContentRecordClonerForm.new(clone_params.merge(teacher: current_teacher))

    if @form.clone!
      flash[:success] = "Registro de conteúdo por disciplina copiado com sucesso!"
    end
  end

  private

  def render_content_with_multiple_class_numbers
    @class_numbers = resource_params[:class_number].split(',').map(&:strip).sort
    @discipline_content_record.class_number = @class_numbers.first

    if teacher_absence_blocks_content_record?(@discipline_content_record, @class_numbers)
      set_options_by_user
      flash.now[:alert] = I18n.t('discipline_content_records.create.blocked_by_teacher_absence')
      return render :new
    end

    if (alert = optional_holiday_content_alert(@discipline_content_record))
      set_options_by_user
      flash.now[:alert] = alert
      return render :new
    end

    @class_numbers.each do |class_number|
      @discipline_content_record.class_number = class_number

      return render :new if @discipline_content_record.invalid?
    end

    multiple_content_creator = CreateMultipleContents.new(@class_numbers, @discipline_content_record)

    if multiple_content_creator.call
      if params[:modal] == 'true'
        render html: "<script>window.parent.postMessage({ action: 'closeContentModalAndReload' }, '*');</script>".html_safe, layout: false
      else
        respond_with @discipline_content_record, location: discipline_content_records_path
      end
    else
      set_options_by_user

      render :new
    end
  end

  def parse_record_date(value)
    return nil if value.blank?
    return value.to_date if value.respond_to?(:to_date)
    return Date.parse(value) if value.to_s.match?(/\A\d{4}-\d{2}-\d{2}\z/)
    return Date.strptime(value.to_s, '%d/%m/%Y') if value.to_s.match?(%r{\A\d{1,2}/\d{1,2}/\d{4}\z})
    nil
  rescue ArgumentError, TypeError
    nil
  end

  def teacher_absence_blocks_content_record?(discipline_content_record, class_numbers_param = nil)
    return false if current_teacher.blank? || discipline_content_record.blank?

    cr = discipline_content_record.content_record
    return false if cr.blank? || cr.record_date.blank? || cr.classroom_id.blank?

    record_date = cr.record_date.respond_to?(:to_date) ? cr.record_date.to_date : cr.record_date
    class_numbers = if class_numbers_param.present?
                      class_numbers_param.is_a?(String) ? class_numbers_param.split(',').map(&:strip).reject(&:blank?) : Array(class_numbers_param).compact
                    else
                      discipline_content_record.class_number.present? ? [discipline_content_record.class_number] : nil
                    end

    TeacherAbsence.blocks_frequency?(
      classroom_id: cr.classroom_id,
      teacher_id: current_teacher.id,
      absence_date: record_date,
      discipline_id: discipline_content_record.discipline_id.presence,
      class_numbers: class_numbers,
      unity_id: cr.classroom&.unity_id,
      period: nil
    )
  end

  def optional_holiday_content_alert(discipline_content_record)
    if optional_holiday_blocks_content_record?(discipline_content_record)
      content_record = discipline_content_record.content_record
      optional_holiday_content_block_message(content_record.classroom, content_record.record_date)
    elsif optional_holiday_content_already_recorded?(discipline_content_record)
      I18n.t('discipline_content_records.create.optional_holiday_already_recorded')
    end
  end

  def optional_holiday_content_block_message(classroom, date)
    makeup_dates = OptionalHoliday.make_up_dates_on_holiday(
      classroom: classroom,
      date: date,
      period: classroom&.period
    )
    suffix = makeup_dates.present? ? ": #{makeup_dates.map { |makeup_date| I18n.l(makeup_date) }.join(', ')}" : ''

    I18n.t('discipline_content_records.create.blocked_by_optional_holiday', make_up_date: suffix)
  end

  def optional_holiday_blocks_content_record?(discipline_content_record)
    return false if discipline_content_record.blank?

    cr = discipline_content_record.content_record
    return false if cr.blank? || cr.record_date.blank? || cr.classroom_id.blank?

    classroom = cr.classroom || Classroom.find_by(id: cr.classroom_id)
    return false if classroom.blank?

    optional_holiday_blocks_frequency?(
      classroom: classroom,
      date: cr.record_date,
      period: classroom.period
    )
  end

  def fetch_discipline_content_records_by_user
    @discipline_content_records =
      apply_scopes(DisciplineContentRecord
        .includes(content_record: [:classroom, :teacher, :student, :contents, :objectives])
        .by_unity_id(current_unity.id)
        .by_classroom_id(@classrooms.map(&:id))
        .by_discipline_id(@disciplines.map(&:id))
        .order_by_classroom
        .ordered)
  end

  def set_allow_class_number
    @allow_class_number = allow_class_number?
  end

  def allow_class_number?
    return @allow_class_number unless @allow_class_number.nil?

    @allow_class_number = begin
      GeneralConfiguration.current.allow_class_number_on_content_records
    rescue StandardError
      false
    end
  end
  helper_method :allow_class_number?

  def set_number_of_classes
    @number_of_classes = current_school_calendar.number_of_classes
  end

  def validate_class_numbers
    return true unless allow_class_number?
    return true if @class_numbers.present?

    @error_on_class_numbers = true
    flash.now[:alert] = t('errors.daily_frequencies.class_numbers_required_when_not_global_absence')

    false
  end

  # A troca da associação só acontece no save. Não apagar os vínculos antes:
  # se o formulário não reenviar os itens (a lista foi recarregada na edição),
  # o registro perderia conteúdos e objetivos mesmo com a validação falhando.
  def assign_content_and_objective_ids(content_record)
    return if content_record.blank?

    submitted_content_ids = content_ids
    submitted_objective_ids = objective_ids

    if submitted_content_ids.present?
      content_record.content_ids = submitted_content_ids
      content_record.objective_ids = submitted_objective_ids
      return
    end

    return if content_record.content_records_contents.exists?

    content_record.content_ids = []
    content_record.objective_ids = submitted_objective_ids
  end

  def content_ids
    param_content_ids = params[:discipline_content_record][:content_record_attributes][:content_ids] || []
    # Garantir que seja um array mesmo se vier como string vazia
    param_content_ids = [] if param_content_ids.blank?
    # Rejeitar valores vazios, converter para inteiro e rejeitar zeros (IDs inválidos)
    param_content_ids = param_content_ids.reject(&:blank?).map(&:to_i).reject(&:zero?)
    
    # IMPORTANTE: Validar que os IDs são realmente de Content, não de Objective
    # Se um ID de objetivo for enviado por engano, ele será filtrado
    valid_content_ids = param_content_ids.select { |id| Content.exists?(id) }
    if param_content_ids != valid_content_ids
      Rails.logger.warn "=== IDs inválidos filtrados de content_ids: #{(param_content_ids - valid_content_ids).inspect} ==="
      Rails.logger.warn "=== Esses IDs podem ser de Objective ou não existir ==="
    end
    param_content_ids = valid_content_ids
    
    content_descriptions = params[:discipline_content_record][:content_record_attributes][:content_descriptions] || []
    new_contents_ids = content_descriptions.reject(&:blank?).map{|v| Content.find_or_create_by!(description: v).id }
    
    result = (param_content_ids + new_contents_ids).compact.uniq
    result
  end

  def objective_ids
    param_objective_ids = params[:discipline_content_record][:content_record_attributes][:objective_ids] || []
    # Garantir que seja um array mesmo se vier como string vazia
    param_objective_ids = [] if param_objective_ids.blank?
    param_objective_ids = param_objective_ids.reject(&:blank?).map(&:to_i).reject(&:zero?)
    
    # IMPORTANTE: Validar que os IDs são realmente de Objective, não de Content
    # Se um ID de conteúdo for enviado por engano, ele será filtrado
    valid_objective_ids = param_objective_ids.select { |id| Objective.exists?(id) }
    if param_objective_ids != valid_objective_ids
      Rails.logger.warn "=== IDs inválidos filtrados de objective_ids: #{(param_objective_ids - valid_objective_ids).inspect} ==="
      Rails.logger.warn "=== Esses IDs podem ser de Content ou não existir ==="
    end
    param_objective_ids = valid_objective_ids
    
    objective_descriptions =
      params[:discipline_content_record][:content_record_attributes][:objective_descriptions] || []

    @discipline_content_record.content_record.objectives_created_at_position = {}

    param_objective_ids.each_with_index do |objective_id, index|
      @discipline_content_record.content_record.objectives_created_at_position[objective_id.to_i] = index
    end

    new_objectives_ids = objective_descriptions.reject(&:blank?).each_with_index.map { |description, index|
      objective = Objective.find_or_create_by!(description: description)
      @discipline_content_record.content_record.objectives_created_at_position[objective.id] =
        param_objective_ids.size + index

      objective.id
    }

    @ordered_objective_ids = (param_objective_ids + new_objectives_ids).compact.uniq
        
    @ordered_objective_ids
  end

  def resource_params
    # NÃO permitir content_ids e objective_ids aqui - são processados pelos métodos content_ids() e objective_ids()
    # para evitar que o Rails processe automaticamente antes de nós sobrescrevermos
    params.require(:discipline_content_record).permit(
      :class_number,
      :discipline_id,
      content_record_attributes: content_record_attribute_keys
    )
  end

  def content_record_attribute_keys
    keys = [
      :id,
      :unity_id,
      :classroom_id,
      :record_date,
      :daily_activities_record,
      :student_id,
      :content,
      :objective,
      :entry_type
    ]
    keys << content_record_attachment_param_keys if GeneralConfiguration.show_attachment_on_content_records?
    keys
  end

  def content_record_attachment_param_keys
    {
      content_record_attachments_attributes: [
        :id,
        :attachment,
        :attachment_cache,
        :description,
        :_destroy
      ]
    }
  end

  def clone_params
    params.require(:discipline_content_record_cloner_form).permit(
      :discipline_content_record_id,
      discipline_content_record_item_cloner_form_attributes: [
        :uuid,
        :classroom_id,
        :record_date
      ]
    )
  end

  def contents
    @contents = []
    teacher = current_teacher
    classroom = @discipline_content_record.content_record.classroom
    discipline = @discipline_content_record.discipline
    date = @discipline_content_record.content_record.record_date
    student_id = @discipline_content_record.content_record.student_id

    # Busca conteúdos dos planos de aula/ensino da disciplina
    plan_contents = []
    if teacher && classroom && discipline && date
      plan_contents = ContentsForDisciplineRecordFetcher.new(
        teacher, classroom, discipline, date, student_id
      ).fetch
      plan_contents.each { |content| content.is_editable = false }
    end
    
    # Busca conteúdos realmente salvos neste registro específico
    # IMPORTANTE: Só busca conteúdos salvos se o DisciplineContentRecord também estiver persistido
    saved_contents = []
    if @discipline_content_record.persisted? && 
       @discipline_content_record.content_record.persisted? && 
       @discipline_content_record.content_record.contents.present?
      saved_contents = @discipline_content_record.content_record.contents_ordered
      saved_contents.each { |content| content.is_editable = true }
    end
    
    # Combina os conteúdos, priorizando os salvos (marcando como editáveis)
    saved_content_ids = saved_contents.map(&:id)
    @contents = plan_contents.map do |content|
      if saved_content_ids.include?(content.id)
        content.is_editable = true
      end
      content
    end
    
    # Adiciona apenas conteúdos salvos que não estão nos planos
    @contents += saved_contents.reject { |content| plan_contents.map(&:id).include?(content.id) }
    
    @contents.uniq
  end
  helper_method :contents

  def all_contents
    Content.ordered
  end
  helper_method :all_contents

  def objectives
    @objectives = []

    teacher = current_teacher
    classroom = @discipline_content_record.content_record.classroom
    discipline = @discipline_content_record.discipline
    date = @discipline_content_record.content_record.record_date
    student_id = @discipline_content_record.content_record.student_id

    # Busca objetivos dos planos de aula/ensino da disciplina
    plan_objectives = []
    if teacher && classroom && discipline && date
      plan_objectives = ContentsForDisciplineRecordFetcher.new(
        teacher, classroom, discipline, date, student_id
      ).fetch_objectives
      plan_objectives.each { |objective| objective.is_editable = false }
    end

    # Busca objetivos realmente salvos neste registro específico
    # IMPORTANTE: Só busca objetivos salvos se o DisciplineContentRecord também estiver persistido
    saved_objectives = []
    if @discipline_content_record.persisted? && 
       @discipline_content_record.content_record.persisted? && 
       @discipline_content_record.content_record.objectives.present?
      begin
        saved_objectives = @discipline_content_record.content_record.objectives_ordered
        saved_objectives.each { |objective| objective.is_editable = true }
      rescue 
        saved_objectives = []
      end
    end

    # Combina os objetivos, priorizando os salvos (marcando como editáveis)
    saved_objective_ids = saved_objectives.map(&:id)
    @objectives = plan_objectives.map do |objective|
      if saved_objective_ids.include?(objective.id)
        objective.is_editable = true
      end
      objective
    end
    
    # Adiciona objetivos salvos que não estão nos planos
    @objectives += saved_objectives.reject { |objective| plan_objectives.map(&:id).include?(objective.id) }
    
    @objectives.uniq
  end
  helper_method :objectives

  def unities
    @unities = [current_unity]
  end
  helper_method :unities

  def classrooms
    @classrooms = Classroom.by_unity_and_teacher(current_unity.id, current_teacher.id).ordered
  end
  helper_method :classrooms

  def disciplines
    @disciplines = []

    if @discipline_content_record.content_record.classroom.present?
      classroom = @discipline_content_record.content_record.classroom
      @disciplines = filter_disciplines_for_content_registration(
        Discipline.by_teacher_and_classroom(current_teacher.id, classroom.id).ordered,
        classroom
      )
    end

    @disciplines
  end
  helper_method :disciplines

  def set_options_by_user
    # retorna os registros de todas as disciplinas e turmas do professor, somente na visão do professor
    # return fetch_linked_by_teacher unless current_user.current_role_is_admin_or_employee?

    fetch_students_with_disabilities
    @classrooms ||= [current_user_classroom]
    fetch_linked_by_teacher
  end

  def student_enrollments
    StudentEnrollmentsList.new(
      classroom: current_user_classroom,
      discipline: current_user_discipline,
      search_type: :by_year
    ).student_enrollments
  end

  def fetch_students_with_disabilities
    @students = []

    @student_enrollments ||= student_enrollments

    @student_ids = @student_enrollments.collect(&:student_id)

    if is_aee == true
      @students = Student.where(id: @student_ids).ordered
    else
      @students = Student.where(id: @student_ids).where(uses_differentiated_exam_rule: true).ordered
    end
  end

  def fetch_linked_by_teacher
    @fetch_linked_by_teacher ||= TeacherClassroomAndDisciplineFetcher.fetch!(current_teacher.id, current_unity, current_school_year, current_user_classroom)
    # @classrooms ||=  @fetch_linked_by_teacher[:classrooms]
    @disciplines ||= filter_disciplines_for_content_registration(
      @fetch_linked_by_teacher[:disciplines],
      current_user_classroom
    )
  end

  def show_objectives
    GeneralConfiguration.show_objectives?
  end
  helper_method :show_objectives

end
