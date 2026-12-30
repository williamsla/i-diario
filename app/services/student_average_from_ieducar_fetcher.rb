class StudentAverageFromIeducarFetcher
  FAILED_LOOKUP = Object.new

  # found: a etapa tem nota. absent: a consulta confirmou que não há nota.
  # unknown: a API falhou e não dá para apagar a média já gravada.
  class Lookup
    def self.found(score)
      new(score, :found)
    end

    def self.absent
      new(nil, :absent)
    end

    def self.unknown
      new(nil, :unknown)
    end

    attr_reader :score, :status

    def initialize(score, status)
      @score = score
      @status = status
    end

    def found?
      status == :found
    end

    def absent?
      status == :absent
    end
  end

  def initialize(ieducar_api_configuration)
    @ieducar_api_configuration = ieducar_api_configuration
  end

  def fetch(student_id, classroom_id, discipline_id, step_number, include_previous_enrollments: false)
    return nil unless @ieducar_api_configuration.present?

    student = Student.find(student_id)
    classroom = Classroom.find(classroom_id)
    discipline = Discipline.find(discipline_id)

    return nil if student.api_code.blank? || classroom.api_code.blank? || discipline.api_code.blank?

    # Da matrícula desta turma, a mais recente primeiro. Sem nota nela, e só
    # quando o aluno não cursou a etapa aqui, a matrícula anterior do mesmo
    # ano preenche o bimestre (outra escola do município ou nota lançada lá).
    current_ids = current_enrollment_ids(student, classroom)
    enrollments_for_average(student, classroom, include_previous_enrollments).each do |student_enrollment|
      score = score_for_enrollment(
        student_enrollment,
        discipline.api_code,
        step_number,
        school_class_id: school_class_id_for(student_enrollment, classroom, current_ids)
      )
      return score if score.present?
    end

    nil
  rescue IeducarApi::Base::ApiError => error
    log_fetch_error(error)
    nil
  rescue StandardError => error
    log_fetch_error(error, unexpected: true)
    nil
  end

  # Cada item é a matrícula ou o par [matrícula, código da turma no i-Educar].
  # A turma entra na consulta para a matrícula sem enturmação ativa ainda devolver a nota.
  def fetch_from_enrollments(enrollments, discipline_api_code, step_number)
    lookup_from_enrollments(enrollments, discipline_api_code, step_number).score
  end

  def lookup_from_enrollments(enrollments, discipline_api_code, step_number)
    collect_lookup(enrollments, discipline_api_code, step_number, :score)
  end

  # Conceito vem no mesmo campo nota/score, em texto. Não converte para número.
  def concept_lookup_from_enrollments(enrollments, discipline_api_code, step_number)
    collect_lookup(enrollments, discipline_api_code, step_number, :concept)
  end

  def collect_lookup(enrollments, discipline_api_code, step_number, reader)
    return Lookup.unknown if discipline_api_code.blank? || step_number.blank?

    entries = Array(enrollments)
    return Lookup.unknown if entries.empty?

    saw_unknown = false
    entries.each do |student_enrollment, school_class_id|
      outcome = enrollment_outcome(
        student_enrollment,
        discipline_api_code,
        step_number,
        school_class_id: school_class_id,
        reader: reader
      )
      return Lookup.found(outcome.score) if outcome.score.present?

      # Falha na matrícula atual não pode impedir a busca na escola anterior.
      saw_unknown = true unless outcome.absent?
    end

    saw_unknown ? Lookup.unknown : Lookup.absent
  rescue IeducarApi::Base::ApiError => error
    log_fetch_error(error)
    Lookup.unknown
  rescue StandardError => error
    log_fetch_error(error, unexpected: true)
    Lookup.unknown
  end

  private

  def enrollments_for_average(student, classroom, include_previous_enrollments)
    current = StudentClassroomEnrollments.for_student(student.id, classroom.id).reverse
    return current unless include_previous_enrollments

    current_ids = current.map { |enrollment| enrollment.id if enrollment.respond_to?(:id) }.compact
    current + other_enrollments_in_year(student, classroom, current_ids)
  end

  def current_enrollment_ids(student, classroom)
    StudentClassroomEnrollments.for_student(student.id, classroom.id).map { |enrollment|
      enrollment.id if enrollment.respond_to?(:id)
    }.compact
  end

  # A turma entra na consulta para a matrícula sem enturmação ativa ainda devolver a nota.
  def school_class_id_for(enrollment, classroom, current_ids)
    enrollment_id = enrollment.id if enrollment.respond_to?(:id)
    return classroom.api_code if enrollment_id.present? && current_ids.include?(enrollment_id)

    classroom_code_from_enrollment(enrollment).presence || classroom.api_code
  end

  def classroom_code_from_enrollment(enrollment)
    codes = classroom_links_for(enrollment).map { |link| link.classroom_code.presence }.compact
    codes.max_by { |code| code.to_i }
  end

  def classroom_links_for(enrollment)
    if enrollment.respond_to?(:student_enrollment_classrooms)
      links = enrollment.student_enrollment_classrooms
      return Array(links) if links.present?
    end

    return [] unless enrollment.is_a?(StudentEnrollment)

    StudentEnrollmentClassroom.with_discarded.where(student_enrollment_id: enrollment.id).to_a
  rescue StandardError
    []
  end

  def other_enrollments_in_year(student, classroom, except_ids)
    year = classroom.year if classroom.respond_to?(:year)
    return [] if year.blank?

    scope = StudentEnrollment.by_student(student.id).by_year(year)
    scope = scope.where.not(student_enrollments: { id: except_ids }) if except_ids.present?
    scope.distinct.to_a.sort_by { |enrollment| -enrollment.id.to_i }
  end

  def score_for_enrollment(student_enrollment, discipline_api_code, step_number, school_class_id: nil)
    enrollment_outcome(
      student_enrollment,
      discipline_api_code,
      step_number,
      school_class_id: school_class_id
    ).score
  end

  def enrollment_outcome(student_enrollment, discipline_api_code, step_number, school_class_id: nil, reader: :score)
    return Lookup.unknown if student_enrollment.blank? || student_enrollment.api_code.blank?

    records = discipline_records(student_enrollment, discipline_api_code, school_class_id)
    if records.nil?
      result = api.fetch(score_params(student_enrollment, discipline_api_code, school_class_id).merge(stage: step_number))
      logger.info "Result: #{result.inspect}"
      return Lookup.unknown unless result.is_a?(Hash)
      return Lookup.absent if result['data'].blank?

      records = result['data'].is_a?(Array) ? result['data'] : [result['data']]
    end

    stage = stage_record_for(records, step_number)
    value = reader == :concept ? concept_from(stage) : score_from(stage)
    value.present? ? Lookup.found(value) : Lookup.absent
  rescue IeducarApi::Base::ApiError, StandardError => error
    logger.error "Erro ao buscar média da matrícula #{student_enrollment.api_code}: #{error.message}"
    Lookup.unknown
  end

  def discipline_records(student_enrollment, discipline_api_code, school_class_id = nil)
    cached = ReportQueryCache.fetch([:ieducar_student_scores, student_enrollment.api_code, discipline_api_code, school_class_id]) do
      begin
        api.fetch_by_discipline(score_params(student_enrollment, discipline_api_code, school_class_id))
      rescue IeducarApi::Base::ApiError
        FAILED_LOOKUP
      end
    end

    if cached.equal?(FAILED_LOOKUP)
      raise IeducarApi::Base::ApiError, "Falha ao consultar notas da matrícula #{student_enrollment.api_code}"
    end

    cached
  end

  def score_params(student_enrollment, discipline_api_code, school_class_id)
    params = {
      registration_id: student_enrollment.api_code,
      discipline_id: discipline_api_code
    }
    params[:school_class_id] = school_class_id if school_class_id.present?
    params
  end

  def concept_from(stage_data)
    return nil unless stage_data.is_a?(Hash)

    raw = stage_data['score']
    return nil if raw.blank?

    raw.to_s.strip
  end

  def score_from(stage_data)
    return nil unless stage_data.present?

    # Prioridade: recovery_specific_score > recovery_parallel_score > score
    score = stage_data['recovery_specific_score'] ||
            stage_data['recovery_parallel_score'] ||
            stage_data['score']

    return nil if score.blank?

    score.to_f
  end

  def stage_record_for(data, step_number)
    records = data.is_a?(Array) ? data : [data]
    records.find { |item| same_stage?(item, step_number) }
  end

  def same_stage?(item, step_number)
    return false unless item.is_a?(Hash)

    stage = item['stage']
    return false if stage.blank? || step_number.blank?

    stage.to_i == step_number.to_i
  end

  def api
    IeducarApi::StudentAverages.new(@ieducar_api_configuration.to_api)
  end

  def log_fetch_error(error, unexpected: false)
    prefix = unexpected ? 'Erro inesperado ao buscar média do i-educar' : 'Erro ao buscar média do i-educar'
    logger.error "#{prefix}: #{error.message}"
    logger.error "Backtrace: #{error.backtrace.join("\n")}" if error.backtrace
  end

  def logger
    @logger ||= begin
      log_file = Rails.root.join('log', 'student_average_from_ieducar.log')
      logger = Logger.new(log_file, 'daily')
      logger.level = Logger::INFO
      logger.formatter = proc do |severity, datetime, progname, msg|
        "[#{datetime.strftime('%Y-%m-%d %H:%M:%S')}] #{severity} -- #{msg}\n"
      end
      logger
    end
  end
end

