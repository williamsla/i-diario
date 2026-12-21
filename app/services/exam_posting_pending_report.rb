# frozen_string_literal: true

class ExamPostingPendingReport
  POST_TYPES = [
    ApiPostingTypes::ABSENCE,
    ApiPostingTypes::CONCEPTUAL_EXAM,
    ApiPostingTypes::DESCRIPTIVE_EXAM,
    ApiPostingTypes::NUMERICAL_EXAM,
    ApiPostingTypes::SCHOOL_TERM_RECOVERY,
    ApiPostingTypes::FINAL_RECOVERY
  ].freeze

  POST_TYPE_LABELS = {
    ApiPostingTypes::ABSENCE => 'Frequência',
    ApiPostingTypes::CONCEPTUAL_EXAM => 'Avaliação conceitual',
    ApiPostingTypes::DESCRIPTIVE_EXAM => 'Avaliação descritiva',
    ApiPostingTypes::NUMERICAL_EXAM => 'Avaliação numérica',
    ApiPostingTypes::SCHOOL_TERM_RECOVERY => 'Recuperação parcial',
    ApiPostingTypes::FINAL_RECOVERY => 'Recuperação final'
  }.freeze

  class Row
    attr_reader :unity_id, :unity_name, :teacher_id, :teacher_name, :step_number,
                :classroom_name, :post_type, :post_type_label, :last_change_at,
                :last_post_at, :latest_post_at, :latest_status, :error_situation,
                :pending

    def initialize(unity_id:, unity_name:, teacher_id:, teacher_name:, step_number:,
                   classroom_name:, post_type:, post_type_label:, last_change_at:,
                   last_post_at:, latest_post_at:, latest_status:, error_situation:,
                   pending:)
      @unity_id = unity_id
      @unity_name = unity_name
      @teacher_id = teacher_id
      @teacher_name = teacher_name
      @step_number = step_number
      @classroom_name = classroom_name
      @post_type = post_type
      @post_type_label = post_type_label
      @last_change_at = last_change_at
      @last_post_at = last_post_at
      @latest_post_at = latest_post_at
      @latest_status = latest_status
      @error_situation = error_situation
      @pending = pending
    end
  end

  def initialize(year:, unity_id: nil, only_errors: false)
    @year = year.to_i
    @unity_id = unity_id.presence
    @only_errors = ActiveRecord::Type::Boolean.new.cast(only_errors)
  end

  def rows
    @rows ||= build_rows
  end

  def rows_by_unity
    rows.group_by(&:unity_name)
  end

  private

  attr_reader :year, :unity_id, :only_errors

  def build_rows
    last_changes = load_last_changes
    postings = load_postings
    result = []

    unities.each do |unity|
      calendar = calendars_by_unity[unity.id]
      next if calendar.blank?

      school_steps = steps_by_calendar[calendar.id] || []
      next if school_steps.blank?

      last_step_number = school_steps.map(&:step_number).max
      teachers_by_unity[unity.id].to_a.each do |teacher|
        school_steps.each do |step|
          POST_TYPES.each do |post_type|
            next if post_type == ApiPostingTypes::FINAL_RECOVERY && step.step_number != last_step_number

            row = build_row(
              unity: unity,
              teacher: teacher,
              step_number: step.step_number,
              classroom_name: nil,
              post_type: post_type,
              last_change_at: last_changes[change_key(unity.id, teacher.id, step.step_number, post_type, nil)],
              posting_info: postings[posting_key(unity.id, teacher.id, step.step_number, post_type, nil)]
            )
            result << row if row
          end
        end

        classroom_steps_for(unity.id, teacher.id).each do |classroom_step|
          POST_TYPES.each do |post_type|
            next if post_type == ApiPostingTypes::FINAL_RECOVERY && classroom_step[:step_number] != classroom_step[:last_step_number]

            row = build_row(
              unity: unity,
              teacher: teacher,
              step_number: classroom_step[:step_number],
              classroom_name: classroom_step[:classroom_name],
              post_type: post_type,
              last_change_at: last_changes[change_key(unity.id, teacher.id, classroom_step[:step_number], post_type, classroom_step[:classroom_id])],
              posting_info: postings[posting_key(unity.id, teacher.id, classroom_step[:step_number], post_type, classroom_step[:classroom_id])]
            )
            result << row if row
          end
        end
      end
    end

    result
  end

  def build_row(unity:, teacher:, step_number:, classroom_name:, post_type:, last_change_at:, posting_info:)
    last_change_at = parse_time(last_change_at)
    last_completed_at = parse_time(posting_info && posting_info[:last_completed_at])
    latest_status = posting_info && posting_info[:latest_status]
    latest_error = posting_info && posting_info[:latest_error]
    pending = last_change_at.present? && (last_completed_at.blank? || last_change_at > last_completed_at)
    error = latest_status == ApiPostingStatus::ERROR

    return if last_change_at.blank? && posting_info.blank?
    return if only_errors && !error
    return if !only_errors && !pending && !error

    Row.new(
      unity_id: unity.id,
      unity_name: unity.name,
      teacher_id: teacher.id,
      teacher_name: teacher.name,
      step_number: step_number,
      classroom_name: classroom_name,
      post_type: post_type,
      post_type_label: POST_TYPE_LABELS[post_type],
      last_change_at: last_change_at,
      last_post_at: last_completed_at,
      latest_post_at: parse_time(posting_info && posting_info[:latest_post_at]),
      latest_status: latest_status,
      error_situation: error_situation_for(latest_status, latest_error, pending),
      pending: pending
    )
  end

  def error_situation_for(status, error_message, pending)
    return error_message.presence || 'Ocorreu erro' if status == ApiPostingStatus::ERROR
    return 'Em andamento' if status == ApiPostingStatus::STARTED
    return 'Há alteração após o último envio' if pending
    return 'Finalizada' if status == ApiPostingStatus::COMPLETED

    'Nunca enviado'
  end

  def unities
    @unities ||= begin
      scope = Unity.ordered
      scope = scope.by_id(unity_id) if unity_id.present?
      scope.to_a
    end
  end

  def calendars_by_unity
    @calendars_by_unity ||= SchoolCalendar.by_year(year).where(unity_id: unities.map(&:id)).index_by(&:unity_id)
  end

  def steps_by_calendar
    @steps_by_calendar ||= SchoolCalendarStep.where(school_calendar_id: calendars_by_unity.values.map(&:id))
                                             .ordered
                                             .group_by(&:school_calendar_id)
  end

  def teachers_by_unity
    @teachers_by_unity ||= unities.each_with_object({}) do |unity, hash|
      hash[unity.id] = Teacher.by_unity_id(unity.id).by_year(year).order_by_name
    end
  end

  def classroom_steps_for(unity_id, teacher_id)
    classroom_steps_index[[unity_id, teacher_id]] || []
  end

  def classroom_steps_index
    @classroom_steps_index ||= load_classroom_steps
  end

  def load_classroom_steps
    calendar_ids = calendars_by_unity.values.map(&:id)
    return {} if calendar_ids.blank?

    records = SchoolCalendarClassroomStep.joins(school_calendar_classroom: :classroom)
                                         .where(school_calendar_classrooms: { school_calendar_id: calendar_ids })
                                         .select(
                                           'school_calendar_classroom_steps.*',
                                           'school_calendar_classrooms.classroom_id',
                                           'school_calendar_classrooms.school_calendar_id',
                                           'classrooms.description AS classroom_name',
                                           'classrooms.unity_id AS classroom_unity_id'
                                         )

    classroom_ids = records.map(&:classroom_id).uniq
    teachers_by_classroom = TeacherDisciplineClassroom.by_year(year)
                                                      .where(classroom_id: classroom_ids)
                                                      .pluck(:classroom_id, :teacher_id)
                                                      .each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(classroom_id, teacher_id), hash|
      hash[classroom_id] << teacher_id
    end

    last_step_by_classroom = records.group_by(&:classroom_id).transform_values { |steps| steps.map(&:step_number).max }

    records.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |step, hash|
      teachers_by_classroom[step.classroom_id].uniq.each do |teacher_id|
        hash[[step.classroom_unity_id.to_i, teacher_id]] << {
          classroom_id: step.classroom_id,
          classroom_name: step.classroom_name,
          step_number: step.step_number,
          last_step_number: last_step_by_classroom[step.classroom_id]
        }
      end
    end
  end

  def load_last_changes
    changes = {}
    merge_changes(changes, absence_last_changes, ApiPostingTypes::ABSENCE)
    merge_changes(changes, conceptual_last_changes, ApiPostingTypes::CONCEPTUAL_EXAM)
    merge_changes(changes, descriptive_last_changes, ApiPostingTypes::DESCRIPTIVE_EXAM)
    merge_changes(changes, numerical_last_changes, ApiPostingTypes::NUMERICAL_EXAM)
    merge_changes(changes, school_term_recovery_last_changes, ApiPostingTypes::SCHOOL_TERM_RECOVERY)
    merge_changes(changes, final_recovery_last_changes, ApiPostingTypes::FINAL_RECOVERY)
    changes
  end

  def merge_changes(changes, records, post_type)
    records.each do |record|
      classroom_id = record['classroom_id'].present? ? record['classroom_id'].to_i : nil
      keys = [change_key(record['unity_id'].to_i, record['teacher_id'].to_i, record['step_number'].to_i, post_type, classroom_id)]
      keys << change_key(record['unity_id'].to_i, record['teacher_id'].to_i, record['step_number'].to_i, post_type, nil) if classroom_id

      keys.each do |key|
        current = changes[key]
        changes[key] = record['last_change'] if current.blank? || parse_time(record['last_change']) > parse_time(current)
      end
    end
  end

  def change_key(unity_id, teacher_id, step_number, post_type, classroom_id)
    [unity_id, teacher_id, step_number, post_type, classroom_id]
  end

  def posting_key(unity_id, teacher_id, step_number, post_type, classroom_id)
    [unity_id, teacher_id, step_number, post_type, classroom_id]
  end

  def load_postings
    sql = sanitize(
      [
        <<-SQL.squish,
          SELECT
            iaep.teacher_id,
            iaep.post_type,
            iaep.status,
            iaep.created_at,
            iaep.error_message,
            iaep.full_error_message,
            COALESCE(sc.unity_id, sc_classroom.unity_id) AS unity_id,
            COALESCE(scs.step_number, sccs.step_number) AS step_number,
            scc.classroom_id
          FROM ieducar_api_exam_postings iaep
          LEFT JOIN school_calendar_steps scs ON scs.id = iaep.school_calendar_step_id
          LEFT JOIN school_calendars sc ON sc.id = scs.school_calendar_id
          LEFT JOIN school_calendar_classroom_steps sccs ON sccs.id = iaep.school_calendar_classroom_step_id
          LEFT JOIN school_calendar_classrooms scc ON scc.id = sccs.school_calendar_classroom_id
          LEFT JOIN school_calendars sc_classroom ON sc_classroom.id = scc.school_calendar_id
          WHERE iaep.teacher_id IS NOT NULL
            AND COALESCE(sc.year, sc_classroom.year) = :year
            AND (:unity_id IS NULL OR COALESCE(sc.unity_id, sc_classroom.unity_id) = :unity_id)
          ORDER BY iaep.created_at ASC, iaep.id ASC
        SQL
        { year: year, unity_id: unity_id }
      ]
    )

    connection.select_all(sql).each_with_object({}) do |record, hash|
      classroom_id = record['classroom_id'].present? ? record['classroom_id'].to_i : nil
      keys = [posting_key(record['unity_id'].to_i, record['teacher_id'].to_i, record['step_number'].to_i, record['post_type'], classroom_id)]
      keys << posting_key(record['unity_id'].to_i, record['teacher_id'].to_i, record['step_number'].to_i, record['post_type'], nil) if classroom_id

      keys.each do |key|
        info = hash[key] ||= {}
        info[:latest_post_at] = record['created_at']
        info[:latest_status] = record['status']
        info[:latest_error] = record['full_error_message'].presence || record['error_message']
        info[:last_completed_at] = record['created_at'] if record['status'] == ApiPostingStatus::COMPLETED
      end
    end
  end

  def absence_last_changes
    school_sql = sanitize(
      [
        <<-SQL.squish,
          SELECT c.unity_id,
                 df.owner_teacher_id AS teacher_id,
                 scs.step_number,
                 CAST(NULL AS integer) AS classroom_id,
                 MAX(dfs.updated_at) AS last_change
          FROM daily_frequencies df
          INNER JOIN daily_frequency_students dfs
            ON dfs.daily_frequency_id = df.id
           AND dfs.discarded_at IS NULL
          INNER JOIN classrooms c ON c.id = df.classroom_id AND c.discarded_at IS NULL
          INNER JOIN school_calendars sc ON sc.unity_id = c.unity_id AND sc.year = c.year
          INNER JOIN school_calendar_steps scs
            ON scs.school_calendar_id = sc.id
           AND df.frequency_date BETWEEN scs.start_at AND scs.end_at
          WHERE c.year = :year
            AND df.owner_teacher_id IS NOT NULL
            AND (:unity_id IS NULL OR c.unity_id = :unity_id)
          GROUP BY c.unity_id, df.owner_teacher_id, scs.step_number
        SQL
        { year: year, unity_id: unity_id }
      ]
    )

    classroom_sql = sanitize(
      [
        <<-SQL.squish,
          SELECT c.unity_id,
                 df.owner_teacher_id AS teacher_id,
                 sccs.step_number,
                 c.id AS classroom_id,
                 MAX(dfs.updated_at) AS last_change
          FROM daily_frequencies df
          INNER JOIN daily_frequency_students dfs
            ON dfs.daily_frequency_id = df.id
           AND dfs.discarded_at IS NULL
          INNER JOIN classrooms c ON c.id = df.classroom_id AND c.discarded_at IS NULL
          INNER JOIN school_calendar_classrooms scc ON scc.classroom_id = c.id
          INNER JOIN school_calendar_classroom_steps sccs
            ON sccs.school_calendar_classroom_id = scc.id
           AND df.frequency_date BETWEEN sccs.start_at AND sccs.end_at
          WHERE c.year = :year
            AND df.owner_teacher_id IS NOT NULL
            AND (:unity_id IS NULL OR c.unity_id = :unity_id)
          GROUP BY c.unity_id, df.owner_teacher_id, sccs.step_number, c.id
        SQL
        { year: year, unity_id: unity_id }
      ]
    )

    connection.select_all(school_sql).to_a + connection.select_all(classroom_sql).to_a
  end

  def conceptual_last_changes
    teacher_step_changes(
      <<-SQL.squish
        SELECT c.unity_id,
               tdc.teacher_id,
               ce.step_number,
               CAST(NULL AS integer) AS classroom_id,
               MAX(cev.updated_at) AS last_change
        FROM conceptual_exams ce
        INNER JOIN conceptual_exam_values cev ON cev.conceptual_exam_id = ce.id
        INNER JOIN classrooms c ON c.id = ce.classroom_id AND c.discarded_at IS NULL
        INNER JOIN teacher_discipline_classrooms tdc
          ON tdc.classroom_id = c.id
         AND tdc.year = c.year
         AND tdc.active = TRUE
         AND tdc.discarded_at IS NULL
        WHERE ce.discarded_at IS NULL
          AND c.year = :year
          AND (:unity_id IS NULL OR c.unity_id = :unity_id)
        GROUP BY c.unity_id, tdc.teacher_id, ce.step_number
      SQL
    )
  end

  def descriptive_last_changes
    teacher_step_changes(
      <<-SQL.squish
        SELECT c.unity_id,
               tdc.teacher_id,
               de.step_number,
               CAST(NULL AS integer) AS classroom_id,
               MAX(des.updated_at) AS last_change
        FROM descriptive_exams de
        INNER JOIN descriptive_exam_students des
          ON des.descriptive_exam_id = de.id
         AND des.discarded_at IS NULL
        INNER JOIN classrooms c ON c.id = de.classroom_id AND c.discarded_at IS NULL
        INNER JOIN teacher_discipline_classrooms tdc
          ON tdc.classroom_id = c.id
         AND tdc.year = c.year
         AND tdc.active = TRUE
         AND tdc.discarded_at IS NULL
        WHERE c.year = :year
          AND (:unity_id IS NULL OR c.unity_id = :unity_id)
        GROUP BY c.unity_id, tdc.teacher_id, de.step_number
      SQL
    )
  end

  def numerical_last_changes
    school_sql = sanitize(
      [
        <<-SQL.squish,
          SELECT c.unity_id,
                 tdc.teacher_id,
                 scs.step_number,
                 CAST(NULL AS integer) AS classroom_id,
                 MAX(dns.updated_at) AS last_change
          FROM avaliations ava
          INNER JOIN classrooms c ON c.id = ava.classroom_id AND c.discarded_at IS NULL
          INNER JOIN daily_notes dn ON dn.avaliation_id = ava.id
          INNER JOIN daily_note_students dns
            ON dns.daily_note_id = dn.id
           AND dns.discarded_at IS NULL
          INNER JOIN teacher_discipline_classrooms tdc
            ON tdc.discipline_id = ava.discipline_id
           AND tdc.classroom_id = c.id
           AND tdc.year = c.year
           AND tdc.active = TRUE
           AND tdc.discarded_at IS NULL
          INNER JOIN school_calendars sc ON sc.unity_id = c.unity_id AND sc.year = c.year
          INNER JOIN school_calendar_steps scs
            ON scs.school_calendar_id = sc.id
           AND ava.test_date BETWEEN scs.start_at AND scs.end_at
          WHERE c.year = :year
            AND (:unity_id IS NULL OR c.unity_id = :unity_id)
          GROUP BY c.unity_id, tdc.teacher_id, scs.step_number
        SQL
        { year: year, unity_id: unity_id }
      ]
    )

    classroom_sql = sanitize(
      [
        <<-SQL.squish,
          SELECT c.unity_id,
                 tdc.teacher_id,
                 sccs.step_number,
                 c.id AS classroom_id,
                 MAX(dns.updated_at) AS last_change
          FROM avaliations ava
          INNER JOIN classrooms c ON c.id = ava.classroom_id AND c.discarded_at IS NULL
          INNER JOIN daily_notes dn ON dn.avaliation_id = ava.id
          INNER JOIN daily_note_students dns
            ON dns.daily_note_id = dn.id
           AND dns.discarded_at IS NULL
          INNER JOIN teacher_discipline_classrooms tdc
            ON tdc.discipline_id = ava.discipline_id
           AND tdc.classroom_id = c.id
           AND tdc.year = c.year
           AND tdc.active = TRUE
           AND tdc.discarded_at IS NULL
          INNER JOIN school_calendar_classrooms scc ON scc.classroom_id = c.id
          INNER JOIN school_calendar_classroom_steps sccs
            ON sccs.school_calendar_classroom_id = scc.id
           AND ava.test_date BETWEEN sccs.start_at AND sccs.end_at
          WHERE c.year = :year
            AND (:unity_id IS NULL OR c.unity_id = :unity_id)
          GROUP BY c.unity_id, tdc.teacher_id, sccs.step_number, c.id
        SQL
        { year: year, unity_id: unity_id }
      ]
    )

    connection.select_all(school_sql).to_a + connection.select_all(classroom_sql).to_a
  end

  def school_term_recovery_last_changes
    teacher_step_changes(
      <<-SQL.squish
        SELECT c.unity_id,
               tdc.teacher_id,
               strdr.step_number,
               CAST(NULL AS integer) AS classroom_id,
               MAX(rdrs.updated_at) AS last_change
        FROM recovery_diary_records rdr
        INNER JOIN classrooms c ON c.id = rdr.classroom_id AND c.discarded_at IS NULL
        INNER JOIN school_term_recovery_diary_records strdr ON strdr.recovery_diary_record_id = rdr.id
        INNER JOIN recovery_diary_record_students rdrs
          ON rdrs.recovery_diary_record_id = rdr.id
         AND rdrs.discarded_at IS NULL
        INNER JOIN teacher_discipline_classrooms tdc
          ON tdc.classroom_id = c.id
         AND tdc.year = c.year
         AND tdc.active = TRUE
         AND tdc.discarded_at IS NULL
        WHERE c.year = :year
          AND (:unity_id IS NULL OR c.unity_id = :unity_id)
        GROUP BY c.unity_id, tdc.teacher_id, strdr.step_number
      SQL
    )
  end

  def final_recovery_last_changes
    sql = sanitize(
      [
        <<-SQL.squish,
          SELECT c.unity_id,
                 tdc.teacher_id,
                 MAX(scs.step_number) AS step_number,
                 CAST(NULL AS integer) AS classroom_id,
                 MAX(rdrs.updated_at) AS last_change
          FROM final_recovery_diary_records frdr
          INNER JOIN recovery_diary_records rdr ON rdr.id = frdr.recovery_diary_record_id
          INNER JOIN recovery_diary_record_students rdrs
            ON rdrs.recovery_diary_record_id = rdr.id
           AND rdrs.discarded_at IS NULL
          INNER JOIN classrooms c ON c.id = rdr.classroom_id AND c.discarded_at IS NULL
          INNER JOIN teacher_discipline_classrooms tdc
            ON tdc.classroom_id = c.id
           AND tdc.year = c.year
           AND tdc.active = TRUE
           AND tdc.discarded_at IS NULL
          INNER JOIN school_calendars sc ON sc.id = frdr.school_calendar_id
          INNER JOIN school_calendar_steps scs
            ON scs.school_calendar_id = sc.id
          WHERE c.year = :year
            AND sc.year = :year
            AND (:unity_id IS NULL OR c.unity_id = :unity_id)
          GROUP BY c.unity_id, tdc.teacher_id
        SQL
        { year: year, unity_id: unity_id }
      ]
    )

    connection.select_all(sql).to_a
  end

  def teacher_step_changes(query)
    sql = sanitize([query, { year: year, unity_id: unity_id }])
    connection.select_all(sql).to_a
  end

  def parse_time(value)
    return if value.blank?
    return value.in_time_zone if value.respond_to?(:in_time_zone)

    Time.zone.parse(value.to_s)
  end

  def sanitize(array)
    ActiveRecord::Base.send(:sanitize_sql_array, array)
  end

  def connection
    ActiveRecord::Base.connection
  end
end
