class AttendanceRecordReportForm
  include ActiveModel::Model

  attr_accessor :unity_id,
                :classroom_id,
                :period,
                :discipline_id,
                :class_numbers,
                :start_at,
                :end_at,
                :school_calendar_year,
                :current_teacher_id,
                :school_calendar,
                :second_teacher_signature,
                :show_only_discipline_days,
                :all_periods,
                :exact_period

  validates :start_at, presence: true, date: true, timeliness: {
    on_or_before: :end_at, type: :date, on_or_before_message: I18n.t('errors.messages.on_or_before_message')
  }
  validates :end_at, presence: true, date: true, timeliness: {
    on_or_after: :start_at, type: :date, on_or_after_message: I18n.t('errors.messages.on_or_after_message')
  }
  validates :unity_id, presence: true
  validates :classroom_id, presence: true
  validates :period, presence: true
  validates :discipline_id, presence: true, unless: :global_absence?
  validates :class_numbers, presence: true, unless: :global_absence?
  validates :start_at, presence: true
  validates :end_at, presence: true
  validates :school_calendar_year, presence: true
  validates :school_calendar, presence: true
  validate :must_have_daily_frequencies

  def daily_frequencies
    @daily_frequencies ||= fetch_daily_frequencies
  end

  def fetch_daily_frequencies
    frequencies = DailyFrequencyQuery.call(
      classroom_id: classroom_id,
      period: period_for_frequency_query,
      exact_period: exact_period?,
      frequency_date: start_at..end_at,
      discipline_id: !global_absence? && discipline_id,
      class_numbers: !global_absence? && normalized_class_numbers,
      skip_includes: true
    ).group_by(&:frequency_date).map do |frequency_date, frequencies_aux|
      collapse_frequencies_for_date(frequencies_aux)
    end.flatten

    # Aplica filtros baseado no checkbox e tipo de frequência
    if show_only_discipline_days == 1 || show_only_discipline_days == true || show_only_discipline_days == '1'
      if global_absence?
        # Frequência geral
        if has_lesson_board_for_any_discipline?
          # Exibe somente os dias que tenham aulas de alguma disciplina do professor
          teacher_weekdays = get_teacher_weekdays_for_any_discipline
          frequencies.select do |frequency|
            weekday_name = frequency.frequency_date.strftime("%A").downcase
            teacher_weekdays.include?(weekday_name) || frequency.frequency_date.saturday?
          end          
        end        
      end      
    end

    frequencies
  end

  # Usa o período escolhido no formulário. Só amplia para todos os turnos quando o período
  # é Integral (ou está em branco em turma que não é infantil).
  def period_for_frequency_query
    selected = period.presence
    return selected if selected.present? && selected.to_s != Periods::FULL.to_s
    return selected if is_infantil?

    Periods::FULL
  end

  def normalized_class_numbers
    return if class_numbers.blank?
    return class_numbers if class_numbers.is_a?(String)
    return class_numbers.join(',') if class_numbers.respond_to?(:join)

    class_numbers.to_s
  end

  def all_periods?
    ActiveRecord::Type::Boolean.new.cast(all_periods)
  end

  def exact_period?
    ActiveRecord::Type::Boolean.new.cast(exact_period)
  end

  def collapse_frequencies_for_date(frequencies_aux)
    if all_periods?
      return frequencies_aux.sort_by { |frequency|
        [frequency.period.to_i, frequency.class_number.to_i, frequency_entry_sort(frequency)]
      }
    end

    # A aula normal continua com uma coluna por número. Reposição e atividade
    # extra permanecem ao lado, mesmo quando repetem esse número em outro turno.
    frequencies_aux
      .group_by { |frequency| [frequency.class_number.to_s, frequency_entry_group(frequency)] }
      .map { |_key, same_class| preferred_frequency(same_class) }
      .sort_by { |frequency| [frequency.class_number.to_i, frequency_entry_sort(frequency)] }
  end

  def frequency_entry_group(frequency)
    return '' unless frequency.respond_to?(:entry_type)

    type = frequency.entry_type.to_s
    return type if [ContentRecordEntryTypes::MAKEUP, ContentRecordEntryTypes::EXTRA_ACTIVITY].include?(type)

    ''
  end

  def frequency_entry_sort(frequency)
    case frequency_entry_group(frequency)
    when ContentRecordEntryTypes::MAKEUP then 1
    when ContentRecordEntryTypes::EXTRA_ACTIVITY then 2
    else 0
    end
  end

  def preferred_frequency(frequencies_aux)
    return frequencies_aux.first if frequencies_aux.one?

    # Com período específico (matutino/vespertino), não preferir registro Integral.
    if period.present? && period.to_s != Periods::FULL.to_s
      return frequencies_aux.find { |frequency| frequency.period.to_s == period.to_s } || frequencies_aux.first
    end

    frequencies_aux.find { |frequency| frequency.period.to_i == Periods::FULL.to_i } || frequencies_aux.first
  end

  def has_lesson_board?
    return false if classroom_id.blank? || discipline_id.blank?

    LessonsBoardLessonWeekday
      .joins(lessons_board_lesson: [lessons_board: [classrooms_grade: :classroom]])
      .joins(:teacher_discipline_classroom)
      .where(classrooms: { id: classroom_id })
      .where(teacher_discipline_classrooms: { discipline_id: discipline_id })
      .where.not(weekday: nil)
      .where.not(teacher_discipline_classroom_id: nil)
      .exists?
  end

  def has_lesson_board_for_any_discipline?
    return false if current_teacher_id.blank? || classroom_id.blank?

    LessonsBoardLessonWeekday
      .joins(lessons_board_lesson: [lessons_board: [classrooms_grade: :classroom]])
      .joins(:teacher_discipline_classroom)
      .where(classrooms: { id: classroom_id })
      .where(teacher_discipline_classrooms: { teacher_id: current_teacher_id })
      .where(teacher_discipline_classrooms: { active: true })
      .where(teacher_discipline_classrooms: { discarded_at: nil })
      .where.not(weekday: nil)
      .where.not(teacher_discipline_classroom_id: nil)
      .exists?
  end

  def get_teacher_weekdays_for_any_discipline
    return [] if current_teacher_id.blank? || classroom_id.blank?

    periods = [period].compact
    periods = [Periods::FULL, Periods::MATUTINAL, Periods::VESPERTINAL, Periods::NIGHT] if periods.empty?

    # Busca os weekdays do professor no quadro de horários de qualquer disciplina
    weekdays = LessonsBoardLessonWeekday
      .joins(lessons_board_lesson: [lessons_board: [classrooms_grade: :classroom]])
      .joins(:teacher_discipline_classroom)
      .where(classrooms: { id: classroom_id })
      .where(lessons_boards: { period: periods })
      .where(teacher_discipline_classrooms: { teacher_id: current_teacher_id })
      .where(teacher_discipline_classrooms: { active: true })
      .where(teacher_discipline_classrooms: { discarded_at: nil })
      .where.not(weekday: nil)
      .where.not(teacher_discipline_classroom_id: nil)
      .distinct
      .pluck(:weekday)

    # Se não encontrou nada, tenta sem filtrar por período
    if weekdays.empty?
      weekdays = LessonsBoardLessonWeekday
        .joins(lessons_board_lesson: [lessons_board: [classrooms_grade: :classroom]])
        .joins(:teacher_discipline_classroom)
        .where(classrooms: { id: classroom_id })
        .where(teacher_discipline_classrooms: { teacher_id: current_teacher_id })
        .where(teacher_discipline_classrooms: { active: true })
        .where(teacher_discipline_classrooms: { discarded_at: nil })
        .where.not(weekday: nil)
        .where.not(teacher_discipline_classroom_id: nil)
        .distinct
        .pluck(:weekday)
    end

    weekdays.uniq
  end

  def frequency_by_discipline?
    return false if classroom_id.blank? || discipline_id.blank?

    grade_ids = Classroom.find(classroom_id).classrooms_grades.pluck(:grade_id)
    
    TeacherDisciplineClassroom.where(
      classroom_id: classroom_id,
      discipline_id: discipline_id,
      grade_id: grade_ids,
      allow_absence_by_discipline: 1,
      active: true,
      discarded_at: nil
    ).exists?
  end

  def school_calendar_events
    events_by_day = []
    events = school_calendar.events
                            .events_to_report
                            .by_date_between(start_at, end_at)
                            .all_events_for_classroom(classroom)
                            .where(
                              SchoolCalendarEvent.arel_table[:discipline_id].eq(nil).or(
                                SchoolCalendarEvent.arel_table[:discipline_id].eq(discipline_id)
                              )
                            )
                            .ordered

    events.each do |event|
      (event.start_date..event.end_date).each do |date|
        events_by_day << {
          date: date,
          legend: event.legend,
          description: event.description,
          type: event.event_type
        }
      end
    end
    events_by_day
  end

  def enrollment_classrooms_list
    adjusted_period = period != Periods::FULL ? period : nil

    @enrollment_classrooms_list ||= StudentEnrollmentClassroomsRetriever.call(
      classrooms: classroom_id,
      disciplines: discipline_id,
      start_at: start_at,
      end_at: end_at,
      search_type: :by_date_range,
      show_inactive: false,
      period: adjusted_period
    )
  end

  def student_enrollment_ids
    @student_enrollment_ids ||= enrollment_classrooms_list.map { |student_enrollment|
      student_enrollment[:student_enrollment].id
    }
  end

  def students_frequencies_percentage
    percentage_by_student = {}

    absences_students.each do |student_enrollment_id, absences_student|
      percentage = calculate_percentage(absences_student[:count_days], absences_student[:absences])
      percentage_by_student = percentage_by_student.merge({ student_enrollment_id => percentage })
    end

    percentage_by_student
  end

  private

  def days_enrollment
    days = daily_frequencies.map(&:frequency_date).uniq
    students_ids = daily_frequency_students_by_frequency_id.values.flatten.map(&:student_id).uniq

    EnrollmentFromStudentFetcher.new.current_enrollments(students_ids, classroom_id, days)
  end

  def global_absence?
    return true if classroom_id.blank?
    return false if frequency_type_for_classroom_and_discipline == FrequencyTypes::BY_DISCIPLINE

    true
  end

  def is_infantil?
    return false if classroom_id.blank?

    @is_infantil ||= begin
      classroom.classrooms_grades.any? do |classroom_grade|
        grade = classroom_grade.grade
        next false if grade.blank?

        course_description = I18n.transliterate(grade.course&.description.to_s.downcase)
        next true if course_description.match?(/infantil|aee/)

        description = I18n.transliterate(grade.description.to_s.downcase)
        description.match?(/creche|pre|pre-escola|maternal|bercario|jardim|infantil|aee/)
      end
    end
  end

  def must_have_daily_frequencies
    return if errors.present?

    errors.add(:daily_frequencies, :must_have_daily_frequencies) if daily_frequencies.count.zero?
  end

  def classroom
    @classroom ||= Classroom.includes(classrooms_grades: [:exam_rule, { grade: :course }]).find(@classroom_id)
  end

  def teacher
    @teacher ||= Teacher.find(@current_teacher_id)
  end

  def frequency_type_for_classroom_and_discipline
    @frequency_type_for_classroom_and_discipline ||= begin
      if classroom.blank?
        FrequencyTypes::GENERAL
      else
        exam_rule_frequency_type = classroom.classrooms_grades.first&.exam_rule&.frequency_type
        if exam_rule_frequency_type == FrequencyTypes::BY_DISCIPLINE
          FrequencyTypes::BY_DISCIPLINE
        elsif discipline_id.blank? || @current_teacher_id.blank?
          FrequencyTypes::GENERAL
        else
          grade_ids = classroom.classrooms_grades.map(&:grade_id)
          linked_by_discipline = TeacherDisciplineClassroom.where(
            teacher_id: @current_teacher_id,
            classroom_id: classroom_id,
            discipline_id: discipline_id,
            year: classroom.year,
            grade_id: grade_ids,
            allow_absence_by_discipline: 1,
            active: true,
            discarded_at: nil
          ).exists?

          linked_by_discipline ? FrequencyTypes::BY_DISCIPLINE : FrequencyTypes::GENERAL
        end
      end
    end
  end

  def daily_frequency_students_by_frequency_id
    @daily_frequency_students_by_frequency_id ||= begin
      ids = daily_frequencies.map(&:id)
      ids.empty? ? {} : DailyFrequencyStudent.by_daily_frequency_id(ids).group_by(&:daily_frequency_id)
    end
  end

  def absences_students
    absences_by_student = {}
    count_days = {}
    enrollments = days_enrollment
    @do_not_send_justified_absence = GeneralConfiguration.current.do_not_send_justified_absence
    students_by_frequency_id = daily_frequency_students_by_frequency_id

    daily_frequencies.each do |daily_frequency|
      (students_by_frequency_id[daily_frequency.id] || []).each do |daily_frequency_student|
        student_id = daily_frequency_student.student_id
        next if student_id.nil?

        student_enrollment_id = enrollments[student_id][daily_frequency.frequency_date] if enrollments[student_id]

        next if student_enrollment_id.nil?

        count_days[student_id] ||= 0
        count_day = count_day?(daily_frequency, student_enrollment_id)
        count_days[student_id] += 1 if count_day
        absence = !daily_frequency_student.present
        absence_justification = daily_frequency_student.absence_justification_student_id

        if absence && count_day
          absences_by_student[student_enrollment_id] ||= { :absences => 0, :count_days => 0 }

          if apply_absence?(absence_justification)
            absences_by_student[student_enrollment_id][:absences] += 1
          end
        end

        if absences_by_student.present? && absences_by_student[student_enrollment_id]
          absences_by_student[student_enrollment_id][:count_days] = count_days[student_id]
        end
      end
    end

    absences_by_student
  end

  def apply_absence?(absence_justification)
    true unless @do_not_send_justified_absence && absence_justification.present?
  end

  def calculate_percentage(frequency_days, absences_student)
    total_percentage = 100
    multiplication = absences_student * total_percentage
    (total_percentage - (multiplication / frequency_days)).to_s + '%'
  end

  def count_day?(daily_frequency, student_enrollment)
    frequency_date = daily_frequency.frequency_date

    return false if in_active_search?(student_enrollment, frequency_date) ||
                    inactive_on_date?(frequency_date, student_enrollment) ||
                    exempted_from_discipline?(daily_frequency, student_enrollment)

    true
  end

  def in_active_search?(student_enrollment, frequency_date)
    return false unless active_searches[student_enrollment]

    unique_dates_for_student = active_searches[student_enrollment].uniq

    unique_dates_for_student.include?(frequency_date)
  end

  def active_searches
    @active_searches ||= in_active_searches
  end

  def in_active_searches
    dates = daily_frequencies.map(&:frequency_date).uniq

    active_searches = {}

    ActiveSearch.new.in_active_search_in_range(student_enrollment_ids, dates).each do |active_search|
      next if active_search[:student_id].blank?

      active_search[:student_id].each do |student|
        active_searches[student] ||= []
        active_searches[student] << active_search[:date]
      end
    end

    active_searches
  end

  def inactive_on_date?(frequency_date, student_enrollment)
    return false unless inactives[student_enrollment]

    unique_dates_for_student = inactives[student_enrollment].uniq

    unique_dates_for_student.include?(frequency_date)
  end

  def inactives
    @inactives ||= inactives_on_dates
  end

  def inactives_on_dates
    inactives_on_dates = {}
    ranges = enrollment_date_ranges

    daily_frequencies.map(&:frequency_date).uniq.each do |frequency_date|
      enrollment_classrooms_list.each do |enrollment_classroom|
        student_id = enrollment_classroom[:student].id
        next if ranges.cover?(student_id, frequency_date)

        enrollment_id = enrollment_classroom[:student_enrollment].id
        inactives_on_dates[enrollment_id] ||= []
        inactives_on_dates[enrollment_id] << frequency_date
      end
    end

    inactives_on_dates
  end

  def enrollment_date_ranges
    @enrollment_date_ranges ||= StudentEnrollmentDateRanges.for(
      classroom_id: classroom_id,
      student_ids: enrollment_classrooms_list.map { |enrollment_classroom| enrollment_classroom[:student].id },
      period: period
    )
  end

  def exempted_from_discipline?(daily_frequency, student_enrollment)
    return false if exempts.empty?

    step = step_number_for_date(daily_frequency.frequency_date)

    return false if exempts[student_enrollment].nil?

    exempts[student_enrollment].include?(step)
  end

  def exempts
    @exempts ||= exempts_data
  end

  def exempts_data
    return {} if daily_frequencies.first.discipline_id.blank?

    discipline_id = daily_frequencies.first.discipline_id
    enrollments_ids = student_enrollment_ids
    exempteds_from_discipline = {}

    unique_steps = daily_frequencies.map { |daily_frequency|
      step_number_for_date(daily_frequency.frequency_date)
    }.uniq.compact

    unique_steps.each do |step_number|
      StudentEnrollmentExemptedDiscipline.by_discipline(discipline_id)
                                         .by_step_number(step_number)
                                         .by_student_enrollment(enrollments_ids)
                                         .includes(:student_enrollment)
                                         .each do |student_exempted|
        exempteds_from_discipline[student_exempted.student_enrollment] ||= []
        exempteds_from_discipline[student_exempted.student_enrollment] << step_number
      end
    end

    exempteds_from_discipline
  end

  def step_number_for_date(date)
    step_numbers_by_date[date.to_date]
  end

  def step_numbers_by_date
    @step_numbers_by_date ||= begin
      calendar = school_calendar || daily_frequencies.first.try(:school_calendar)
      return {} if calendar.blank?

      steps = calendar.steps.to_a
      daily_frequencies.each_with_object({}) do |daily_frequency, hash|
        date = daily_frequency.frequency_date.to_date
        next if hash.key?(date)

        step = steps.detect { |item| date >= item.start_at.to_date && date <= item.end_at.to_date }
        hash[date] = step.try(:to_number)
      end
    end
  end
end
