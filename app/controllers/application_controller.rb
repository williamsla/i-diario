require "application_responder"
require 'hexapdf'


class ApplicationController < ActionController::Base
  MAX_STEPS_FOR_SCHOOL_CALENDAR = 4
  rescue_from Exception, :with => :error_generic

  self.responder = ApplicationResponder
  respond_to :html

  include BootstrapFlashHelper
  include Pundit
  skip_around_action :set_locale_from_url
  around_action :handle_customer
  before_action :set_honeybadger_context
  around_action :set_user_current
  around_action :set_thread_origin_type
  around_action :with_report_query_cache

  respond_to :html, :json

  # Prevent CSRF attacks by raising an exception.
  # For APIs, you may want to use :null_session instead.
  #protect_from_forgery with: :exception
  protect_from_forgery with: :null_session, prepend: true

  before_action :check_entity_status
  before_action :authenticate_user!
  before_action :configure_permitted_parameters, if: :devise_controller?
  before_action :check_for_notifications, if: :user_signed_in?
  before_action :check_for_current_user_role, if: :user_signed_in?
  before_action :set_current_unity_id, if: :user_signed_in?
  before_action :set_current_user_role_id, if: :user_signed_in?
  before_action :check_user_has_name, if: :user_signed_in?
  before_action :check_password_expired, if: :user_signed_in?
  before_action :last_activity_at, if: :user_signed_in?

  has_scope :q do |controller, scope, value|
    scope.search(value).limit(10)
  end

  has_scope :filter, type: :hash do |controller, scope, value|
   filters = value.select { |filter_name, filter_value| filter_value.present? }
   filters.each do |filter_name, filter_value|
     scope = scope.send(filter_name, filter_value)
   end

   scope
 end

  rescue_from Pundit::NotAuthorizedError, with: :user_not_authorized
  rescue_from IeducarApi::Base::ApiError, with: :rescue_from_api_error

  protected

  with_options to: :current_user, allow_nil: true do
    delegate :current_unity, :current_teacher, :current_teacher_id, :can_change_school_year?, :current_school_year
    delegate :classroom, :discipline, prefix: true
  end
  alias current_user_unity current_unity
  alias current_user_school_year current_school_year
  helper_method :current_teacher
  helper_method :current_teacher_id
  helper_method :current_unity
  helper_method :current_user_unity
  helper_method :current_user_classroom
  helper_method :current_user_discipline
  helper_method :current_user_school_year
  helper_method :current_school_year
  helper_method :can_change_school_year?
  helper_method :can_launch_in_step?
  helper_method :step_launch_blocked_title
  helper_method :student_portal_user?

  def page
    params[:page] || 1
  end

  def per
    params[:per] || 10
  end

  def policy(record)
    begin
      result = Pundit::PolicyFinder.new(record).policy!.new(current_user, record)
      Rails.logger.info 'LOG: ApplicationController#policy - Policy found'
      result
    rescue
      result = ApplicationPolicy.new(current_user, record)
      Rails.logger.info 'LOG: ApplicationController#policy - Policy fallback'
      result
    end
  end
  helper_method :policy

  def handle_customer(&block)
    if current_entity
      current_entity.using_connection(&block)
    else
      redirect_to '/404'
    end
  ensure
    Entity.current = nil
  end

  def check_entity_status
    redirect_to disabled_entity_path if current_entity.disabled
  end

  def configure_permitted_parameters
    devise_parameter_sanitizer.permit(:sign_in) do |u|
      u.permit(:credentials, :password, :remember_me)
    end

    devise_parameter_sanitizer.permit(:account_update) do |u|
      u.permit(:email, :first_name, :last_name, :login, :phone, :cpf, :current_password, :authorize_email_and_sms)
    end

    devise_parameter_sanitizer.permit(:sign_up) do |u|
      u.permit(:email, :password, :password_confirmation)
    end
  end

  def after_sign_in_path_for(resource_or_scope)
    if !!current_user.receive_news == current_user.receive_news
      super
    else
      flash[:info] = "É importante que seu cadastro no sistema esteja atualizado. Desta forma você poderá receber novidades sobre o produto. Por favor, atualize aqui suas preferências de e-mail."
      edit_account_path
    end
  end

  def check_for_notifications
    return unless current_user.current_role_is_admin_or_employee?

    synchronizations = current_user.synchronizations.unnotified

    return unless synchronizations.exists?

    if (synchronization = synchronizations.completed_unnotified)
      flash.now[:notice] = t('ieducar_api_synchronization.completed')
    elsif (synchronization = current_user.synchronizations.last_error)
      flash.now[:alert] =
        t('ieducar_api_synchronization.error', error: synchronization.error_by_user(current_user))
    end

    synchronization&.notified!
  end

  def check_for_current_user_role
    return if student_portal_user?

    flash.now[:warning] = t('current_role.check.warning') unless valid_current_role?
  end

  def current_entity_configuration
    # Não guardar o registro no Rails.cache: o uploader da logo não volta
    # com o arquivo aberto depois do Marshal, e os relatórios saem sem o brasão.
    @current_entity_configuration ||= EntityConfiguration.first
  end
  helper_method :current_entity_configuration

  def current_entity
    @current_entity ||= Entity.find_by(domain: request.host)
    Entity.current = @current_entity
  end
  helper_method :current_entity

  def current_configuration
    @current_configuration ||= IeducarApiConfiguration.current
  end
  helper_method :current_configuration

  def user_not_authorized(exception)
    policy_name = exception.policy.class.to_s.underscore

    flash[:error] = t "#{policy_name}.#{exception.query}", scope: "pundit", default: :default
    redirect_to(root_path)
  end

  def rescue_from_api_error(exception)
    redirect_to edit_ieducar_api_configurations_path, alert: exception.message
  end

  def current_school_calendar
    @current_school_calendar ||=
      begin
        return if current_user.admin? && current_unity.blank?

        CurrentSchoolCalendarFetcher.new(
          current_unity,
          current_user_classroom,
          current_school_year
        ).fetch
      end
  end
  helper_method :current_school_calendar

  def current_test_setting
    TestSettingFetcher.current(current_user.try(:current_classroom))
  end

  def current_test_setting_step(step)
    TestSettingFetcher.current(current_user.try(:current_classroom), step)
  end

  def current_classroom_grades
    return nil if current_user_classroom.blank?
    ClassroomsGrade.by_classroom_id(current_user_classroom.id).first&.grade
  end
  helper_method :current_classroom_grades

  def classroom_grades
    return [] if current_user_classroom.blank?
    current_user_classroom.classrooms_grades
  end

  def is_infantil
    classroom_grades.any? do |classroom_grade|
      infantil_grade?(classroom_grade.grade)
    end
  end
  helper_method :is_infantil

  def is_fundamental
    classroom_grades.any? do |classroom_grade|
      !infantil_grade?(classroom_grade.grade)
    end
  end
  helper_method :is_fundamental

  def is_multigrade_infantil_fundamental?
    multigrade_infantil_fundamental_classroom?(current_user_classroom)
  end
  helper_method :is_multigrade_infantil_fundamental?

  def filter_disciplines_for_content_registration(disciplines, classroom = current_user_classroom)
    return disciplines unless multigrade_infantil_fundamental_classroom?(classroom)

    allowed_ids = discipline_ids_for_grade_ids(classroom, non_infantil_grade_ids(classroom))
    disciplines.select { |discipline| allowed_ids.include?(discipline.id) }
  end

  def filter_knowledge_areas_for_content_registration(knowledge_areas, classroom = current_user_classroom, keep_ids: [])
    keep_ids = Array(keep_ids).compact.map(&:to_i)

    knowledge_areas = knowledge_areas.reject do |knowledge_area|
      next false if keep_ids.include?(knowledge_area.id)

      PendingRecordsCalculator.discipline_name_excluded?(knowledge_area.description)
    end

    return knowledge_areas unless multigrade_infantil_fundamental_classroom?(classroom)

    allowed_ids = knowledge_area_ids_for_grade_ids(classroom, infantil_grade_ids(classroom)) | keep_ids
    knowledge_areas.select { |knowledge_area| allowed_ids.include?(knowledge_area.id) }
  end

  def is_aee
    classroom_grades.each do |classroom_grade|
      return true if classroom_grade.grade.description.match?(/aee/i)
    end
    return false
  end
  helper_method :is_aee

  def pei_available?
    return @pei_available if defined?(@pei_available)

    classroom = current_user_classroom
    @pei_available =
      if classroom.blank?
        false
      elsif classroom.aee?
        true
      else
        AeeIndividualPlan.differentiated_student_enrolled_for?(current_user)
      end
  end
  helper_method :pei_available?

  def forbid_lesson_plans_for_aee
    return unless is_aee
    return if controller_name == 'knowledge_area_lesson_plans' && current_user.can_show?(controller_name)

    flash[:alert] = I18n.t('aee.errors.lesson_plans_unavailable')
    redirect_to root_path
  end

  # Conteúdo por aluno: turma AEE (todos) ou regular com aluno de regra diferenciada (NEE)
  def content_record_by_student_enabled?
    return @content_record_by_student_enabled if defined?(@content_record_by_student_enabled)

    @content_record_by_student_enabled =
      if is_aee
        true
      elsif current_user_classroom.blank?
        false
      else
        student_ids = StudentEnrollmentsList.new(
          classroom: current_user_classroom,
          discipline: current_user_discipline,
          search_type: :by_year
        ).student_enrollments.map(&:student_id)

        Student.where(id: student_ids, uses_differentiated_exam_rule: true).exists?
      end
  end
  helper_method :content_record_by_student_enabled?

  def students_for_individual_contents(classroom_id)
    classroom = Classroom.find_by(id: classroom_id)
    return Student.none if classroom.blank?

    student_enrollments = StudentEnrollmentsList.new(
      classroom: classroom,
      discipline: current_user_discipline,
      search_type: :by_year
    ).student_enrollments

    students = Student.where(id: student_enrollments.map(&:student_id))
    students = students.where(uses_differentiated_exam_rule: true) unless classroom.aee?
    students.ordered
  end

  def show_aee_area_label?
    is_aee && GeneralConfiguration.current.show_aee_area_label_in_knowledge_area_content_record
  end
  helper_method :show_aee_area_label?

  def has_opinion
    classroom_grades.each do |classroom_grade|
      exam_rule = classroom_grade.exam_rule

      next if exam_rule.blank?

      return true if exam_rule.opinion_type != OpinionTypes::DONT_USE

      differentiated_exam_rule = exam_rule.differentiated_exam_rule

      next if differentiated_exam_rule.blank? 
      return true if differentiated_exam_rule.opinion_type != OpinionTypes::DONT_USE

    end
    return false
  end
  helper_method :has_opinion

  def has_numeric_avaliation
    classroom_grades.each do |classroom_grade|
      exam_rule = classroom_grade.exam_rule

      next if exam_rule.blank?

      return true if [ScoreTypes::NUMERIC, ScoreTypes::NUMERIC_AND_CONCEPT].include?(exam_rule.score_type)
    end

    return false
  end
  helper_method :has_numeric_avaliation

  def has_concept_avaliation
    classroom_grades.each do |classroom_grade|
      exam_rule = classroom_grade.exam_rule

      next if exam_rule.blank?

      return true if [ScoreTypes::CONCEPT, ScoreTypes::NUMERIC_AND_CONCEPT].include?(exam_rule.score_type)
    end
    
    return false
  end
  helper_method :has_concept_avaliation

  # Deprecated: Remover no próximo ano. 
  # Essa verificação só é necessária em Canindé do São Francisco porque eles iniciaram o preenchimento por disicpline e area de conhecimento.
  def started_as_discipline
    DisciplineContentRecord.by_teacher_id(current_teacher.id)
      .by_classroom_id(current_user_classroom.id)
      .any?      
  end
  helper_method :started_as_discipline

  # Deprecated: Remover no próximo ano. 
  # Essa verificação só é necessária em Canindé do São Francisco porque eles iniciaram o preenchimento por disicpline e area de conhecimento.
  def started_as_knowledge_area
    knowledge_area_content_records = KnowledgeAreaContentRecord.by_teacher_id(current_teacher.id)
      .by_classroom_id(current_user_classroom.id)
      .any?     
  end
  helper_method :started_as_knowledge_area

  def steps_fetcher
    @steps_fetcher ||= StepsFetcher.new(current_user_classroom)
  end

  def require_current_year
    return if current_user_school_year

    flash[:alert] = t('errors.general.require_current_year')

    redirect_to root_path
  end

  def require_current_teacher
    return if current_teacher

    flash[:alert] = t('errors.general.require_current_teacher')

    redirect_to root_path
  end

  def require_current_classroom
    return if current_user_classroom

    flash[:alert] = t('errors.general.require_current_classroom')

    redirect_to root_path
  end

  def require_current_discipline
    return if current_user_discipline

    flash[:alert] = t('errors.general.require_current_discipline')

    redirect_to root_path
  end

  def require_current_unity
    return if current_unity
    return if current_user.has_administrator_access_level?

    flash[:alert] = t('errors.general.require_current_unity')

    redirect_to root_path
  end

  def require_allow_to_modify_prev_years
    return if can_change_school_year?
    return unless current_user.current_role_is_admin_or_employee?
    return if allowed_to_modify_after_steps_ended?

    flash[:alert] = t('errors.general.not_allowed_to_modify_prev_years')
    redirect_to root_path
  end

  def can_launch_in_step?(step)
    return false if step.blank?
    return false if unrestricted_posting_on_closed_year?
    return true if current_user&.posting_without_date_restrictions?

    step.posting_started?
  end

  def step_launch_blocked_title(step, i18n_key)
    return t('errors.messages.school_year_closed') if unrestricted_posting_on_closed_year?

    t(i18n_key, date: l(step.start_date_for_posting))
  end

  def redirect_unless_can_launch_in_step!(step, fallback_path)
    return if step.blank? || can_launch_in_step?(step)

    flash[:alert] = if unrestricted_posting_on_closed_year?
                      t('errors.messages.school_year_closed')
                    else
                      t(
                        'errors.messages.step_posting_not_started',
                        date: l(step.start_date_for_posting)
                      )
                    end
    redirect_to fallback_path
  end

  def unrestricted_posting_on_closed_year?
    current_user&.posting_without_date_restrictions? && !current_school_calendar&.opened_year?
  end

  def allowed_to_modify_after_steps_ended?
    within_posting_period = (first_step_start_date_for_posting..last_step_end_date_for_posting).cover?(Date.current)
    return true if within_posting_period

    # Opção desmarcada só libera se o ano letivo da escola ainda estiver aberto
    current_school_calendar&.opened_year && !GeneralConfiguration.block_modifications_after_last_step_ended?
  end


  def valid_current_role?
    CurrentRoleForm.new(
      current_user: current_user,
      current_user_role: current_user.current_user_role,
      current_classroom: current_user.current_classroom,
      current_discipline_id: current_user.current_discipline_id,
      current_knowledge_area_id: current_user.current_knowledge_area_id,
      current_unity: current_user.current_unity,
      current_teacher: current_user.current_teacher,
      current_school_year: current_user.current_school_year
    ).valid?
  end

  def teacher_discipline_score_types(classroom = current_user_classroom)
    score_types = []

    classroom.classrooms_grades.each do |classroom_grade|
      score_types << teacher_discipline_score_type_by_exam_rule(classroom_grade.exam_rule)
    end

    score_types
  end

  def set_current_discipline_id(discipline_id)
    if discipline_id.present? && discipline_id != current_user.current_discipline_id
      current_user.update!(current_discipline_id: discipline_id)
    end
  end

  def current_user_is_employee_or_administrator?
    current_user.assumed_teacher_id.blank? && current_user.current_role_is_admin_or_employee?
  end
  # helper_method :current_user_is_employee_or_administrator

  def teacher_differentiated_discipline_score_types(classroom = nil, discipline = nil)
    classroom ||= current_user_classroom
    discipline ||= current_user_discipline

    score_types = []

    classroom.classrooms_grades.each do |classroom_grade|
      exam_rule = classroom_grade.exam_rule

      next if exam_rule.blank?

      differentiated_exam_rule = exam_rule.differentiated_exam_rule

      if differentiated_exam_rule.blank? || !classroom_grade.classroom.has_differentiated_students?
        score_types << teacher_discipline_score_type_by_exam_rule(exam_rule, classroom, discipline)
      end

      score_types << teacher_discipline_score_type_by_exam_rule(differentiated_exam_rule)
    end

    score_types
  end

  def teacher_discipline_score_type_by_exam_rule(exam_rule, classroom = nil, discipline = nil)
    return if exam_rule.blank?
    return unless (score_type = exam_rule.score_type)
    return if score_type == ScoreTypes::DONT_USE
    return score_type if [ScoreTypes::NUMERIC, ScoreTypes::CONCEPT, ScoreTypes::NUMERIC_AND_CONCEPT].include?(score_type)

    TeacherDisciplineClassroom.find_by(
      classroom: classroom,
      teacher: current_teacher,
      discipline: discipline
    ).score_type
  end

  def set_user_current
    User.current = current_user

    begin
      yield
    ensure
      User.current = nil
    end
  end

  def set_thread_origin_type
    Thread.current[:origin_type] = OriginTypes::WEB

    begin
      yield
    ensure
      Thread.current[:origin_type] = nil
    end
  end

  def with_report_query_cache
    ReportQueryCache.clear!
    yield
  ensure
    ReportQueryCache.clear!
  end

  def allowed_api_header?
    header_name1 = Rails.application.secrets[:AUTH_HEADER_NAME1] || 'TOKEN'
    validation_method1 = Rails.application.secrets[:AUTH_VALIDATION_METHOD1] || '=='
    token1 = Rails.application.secrets[:AUTH_TOKEN1]

    header_name2 = Rails.application.secrets[:AUTH_HEADER_NAME2] || 'TOKEN'
    validation_method2 = Rails.application.secrets[:AUTH_VALIDATION_METHOD2] || '=='
    token2 = Rails.application.secrets[:AUTH_TOKEN2]

    request.headers[header_name1].send(validation_method1, token1) ||
      (token2.present? && request.headers[header_name2].send(validation_method2, token2))
  end

  private

  INFANTIL_GRADE_PATTERN = /creche|pre|pre i|pre ii|pre[- ]escola(r)?|maternal|bercario|jardim|infantil|aee/
  INFANTIL_COURSE_PATTERN = /infantil|aee/

  def infantil_grade?(grade)
    return false if grade.blank?
    return true if infantil_course_description?(grade.course&.description)
    return true if infantil_grade_description?(grade.description) 

    false
  end

  def infantil_grade_description?(description)
    return false if description.blank?

    I18n.transliterate(description.to_s.downcase).match?(INFANTIL_GRADE_PATTERN)
  end

  def infantil_course_description?(description)
    return false if description.blank?

    I18n.transliterate(description.to_s.downcase).match?(INFANTIL_COURSE_PATTERN)
  end

  def multigrade_infantil_fundamental_classroom?(classroom)
    return false if classroom.blank?

    has_infantil = false
    has_non_infantil = false

    classroom.classrooms_grades.each do |classroom_grade|
      if infantil_grade?(classroom_grade.grade)
        has_infantil = true
      else
        has_non_infantil = true
      end
    end

    has_infantil && has_non_infantil
  end

  def infantil_grade_ids(classroom)
    return [] if classroom.blank?

    classroom.classrooms_grades.select do |classroom_grade|
      infantil_grade?(classroom_grade.grade)
    end.map(&:grade_id)
  end

  def non_infantil_grade_ids(classroom)
    return [] if classroom.blank?

    classroom.classrooms_grades.reject do |classroom_grade|
      infantil_grade?(classroom_grade.grade)
    end.map(&:grade_id)
  end

  def discipline_ids_for_grade_ids(classroom, grade_ids)
    return [] if classroom.blank? || grade_ids.blank? || current_teacher.blank?

    TeacherDisciplineClassroom
      .by_teacher_id(current_teacher.id)
      .by_classroom(classroom)
      .by_year(current_school_year)
      .where(grade_id: grade_ids)
      .pluck(:discipline_id)
      .uniq
  end

  def knowledge_area_ids_for_grade_ids(classroom, grade_ids)
    return [] if classroom.blank? || grade_ids.blank? || current_teacher.blank?

    TeacherDisciplineClassroom
      .by_teacher_id(current_teacher.id)
      .by_classroom(classroom)
      .by_year(current_school_year)
      .where(grade_id: grade_ids)
      .joins(:discipline)
      .pluck('disciplines.knowledge_area_id')
      .uniq
  end

  def set_current_user_role_id
    return if request.xhr?
    return if current_user.current_user_role_id?

    role_id = current_user.user_roles.first&.id
    return if role_id.blank?

    current_user.current_user_role_id = role_id
    current_user.save(validate: false)
  end

  def set_current_unity_id
    return if request.xhr?
    return unless current_user.current_role_is_admin_or_employee_or_teacher?
    return if current_user.current_unity_id?
    return unless current_user.current_user_role_id?

    current_user.current_unity_id ||= current_user.current_user_role&.unity_id
    current_user.save
  end

  def current_year_steps
    @current_year_steps ||= begin
      steps = steps_fetcher.steps if current_user_classroom.present?
      year = current_school_year || current_school_calendar.year
      steps ||= SchoolCalendar.find_by(unity_id: current_unity.id, year: year).steps
      steps
    end
  end

  def first_step_start_date_for_posting
    current_year_steps.first.start_date_for_posting
  end

  def last_step_end_date_for_posting
    current_year_steps.last.end_date_for_posting
  end

  def set_honeybadger_context
    if (request.path || '').include?('api/v2')
      classroom_id = params[:classroom_id]
      teacher_id = params[:teacher_id]
      discipline_id = params[:discipline_id]
    else
      classroom_id = current_user_classroom.try(:id)
      teacher_id = current_teacher.try(:id)
      discipline_id = current_user_discipline.try(:id)
    end

    Honeybadger.context(
      entity: current_entity.try(:name),
      current_classroom_id: classroom_id,
      current_teacher_id: teacher_id,
      current_discipline_id: discipline_id,
      current_unity_id: current_unity.try(:id),
      current_year: current_school_year
    )
  end

  def send_pdf(prefix, pdf_to_s)
    name = report_name(prefix)
    File.open("#{Rails.root}/public#{name}", 'wb') do |f|
      f.write(pdf_to_s)
    end

    username = Rails.application.secrets[:REPORTS_SERVER_USERNAME]
    server = Rails.application.secrets[:REPORTS_SERVER_IP]
    dir = Rails.application.secrets[:REPORTS_SERVER_DIR]

    if username && server && dir
      system("rsync -aHAXx --remove-source-files --quiet \"ssh -T -c aes128-gcm@openssh.com -o Compression=no -x \" #{Rails.root}/public#{name} #{username}@#{server}:#{dir}")
    end

    redirect_to name
  end

  def add_pdf_to_merge(pdfTarget, name, render)
    require 'stringio' unless defined?(StringIO)

    localpdf = HexaPDF::Document.new(io: StringIO.new(render.to_s))
    localpdf.pages.each { |page| pdfTarget.pages << pdfTarget.import(page) }
  rescue StandardError => error
    Rails.logger.warn("HexaPDF merge via StringIO falhou (#{error.message}), usando arquivo temporário")
    require 'tempfile'

    Tempfile.create(['pdf_merge', '.pdf']) do |file|
      file.binmode
      file.write(render)
      file.flush
      localpdf = HexaPDF::Document.open(file.path)
      localpdf.pages.each { |page| pdfTarget.pages << pdfTarget.import(page) }
    end
  end

  def merge_pdf(pdfTarget, name)
    full_path_report_diario = "#{Rails.root}/public#{name}"

    # pdfTarget.catalog[:PageMode] = :UseOutlines

    pdfTarget.write(full_path_report_diario, optimize: true)
    
    full_path_report_diario
  end

  def report_name(prefix, qtd_char=10)
    prefix = prefix.sub('/','-')
    "/relatorios/#{prefix}-#{SecureRandom.hex(qtd_char)}.pdf"
  end

  def check_user_has_name
    return if current_user.first_name.present?
    return if target_path?

    flash[:alert] = t('errors.general.check_user_has_name')

    redirect_to edit_account_path
  end

  def student_portal_user?
    return false unless current_user

    current_user.current_access_level == AccessLevel::STUDENT || current_user.only_student?
  end

  def check_password_expired
    days_to_expire_password = GeneralConfiguration.current.days_to_expire_password || 0
    return if current_user.admin? || current_user.only_student? || days_to_expire_password.zero? || target_path?

    days_after_last_password_change = (Date.current - current_user.last_password_change.to_date).to_i
    return if days_after_last_password_change <= days_to_expire_password

    flash[:alert] = t('errors.general.expired_password')

    redirect_to edit_account_path
  end

  def last_activity_at
    return if current_user.last_activity_at&.to_date == Date.current

    current_user.update_columns(last_activity_at: Date.current)
  end

  def target_path?
    request_path = Rails.application.routes.recognize_path(request.path, method: request.env['REQUEST_METHOD'])

    request_path[:controller] == 'accounts' && (request_path[:action] == 'edit' ||
                                                request_path[:action] == 'update')
  end

  def weak_password?(password)
    return false if password.blank?

    # if (password =~ /[A-Z]/).nil? || (password =~ /[a-z]/).nil? || (password =~ /[0-9]/).nil? ||
    #    (password =~ /[!@#\$%^&*?_~-]/).nil?
    #   true
    # else
    #   false
    # end

    false
  end

  def error_generic(expection)
    Rails.logger.error "#{expection.class}: #{expection.message}"
    Rails.logger.error "#{expection.backtrace.join("\n")}"
    # binding.pry
    # set_honeybadger_error(expection)
    
    unless Rails.env.development?
      redirect_to :root
    end
  end

  def set_honeybadger_error(expection)
    flash[:success] = nil
    flash[:alert] = t('errors.general.error')
    Honeybadger.notify(expection)
  end

  def send_mail(subject, body, attach_path, recipient)
    command = "java -cp #{Rails.root}/lib/send-mail.jar Main '#{subject}' '#{body}' '#{attach_path}' '#{recipient}'"
    result = system(command)
    if result == false
      Rails.logger.error "Ocorreu um erro ao enviar o e-mail com o seguinte comando: #{command}"
    end
  end

  def date_to_br(date)
    parts = date.to_s.split('-')
    "#{parts[2]}/#{parts[1]}/#{parts[0]}"
  end

  def get_domain_url
    @domain_url ||= request.host
  end
  helper_method :get_domain_url
  
end
