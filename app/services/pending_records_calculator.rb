class PendingRecordsCalculator
  # Áreas/disciplinas com "EIXO" ou "FICHA" no nome não entram em datas pendentes
  # nem no registro de conteúdo por área de conhecimento.
  EXCLUDED_KNOWLEDGE_AREA_NAME_PATTERNS = [
    /eixo/,
    /ficha/
  ].freeze

  def self.reset_pending_records_discipline_cache!
    @knowledge_area_ids_with_fichas = nil
    @knowledge_area_ids_with_grouper = nil
    @infantil_content_knowledge_area_ids = nil
  end

  def self.exclude_pending_record_row?(discipline_name:, knowledge_area_id: nil, discipline_id: nil)
    # Exclui fichas/eixos tanto como disciplina quanto como área de conhecimento
    # (no iEducar cada eixo pode ser uma área com o mesmo nome da ficha).
    return true if discipline_name_excluded?(discipline_name)
    return false if knowledge_area_id.present?

    return false if discipline_id.blank?

    discipline = Discipline.includes(:knowledge_area).find_by(id: discipline_id)
    discipline_excluded_from_pending_records?(discipline)
  end

  def self.discipline_name_excluded?(name)
    return false if name.blank?

    normalized = I18n.transliterate(name.to_s.downcase)
    EXCLUDED_KNOWLEDGE_AREA_NAME_PATTERNS.any? { |pattern| normalized.match?(pattern) }
  end

  def self.discipline_excluded_from_pending_records?(discipline)
    return true if discipline.blank?

    knowledge_area = discipline.knowledge_area
    knowledge_area_id = knowledge_area&.id

    return true if discipline.grouper? || discipline.descriptor?
    return true if knowledge_area&.group_descriptors?
    return true if discipline_name_excluded?(discipline.description)
    return true if infantil_content_knowledge_area_ids.include?(knowledge_area_id)
    return true if knowledge_area_with_conceptual_ficha?(knowledge_area_id)
    return true if knowledge_area_with_grouper_discipline?(knowledge_area_id)

    false
  end

  def self.knowledge_area_with_conceptual_ficha?(knowledge_area_id)
    return false if knowledge_area_id.blank?

    knowledge_area_ids_with_fichas.include?(knowledge_area_id)
  end

  def self.knowledge_area_with_grouper_discipline?(knowledge_area_id)
    return false if knowledge_area_id.blank?

    knowledge_area_ids_with_grouper.include?(knowledge_area_id)
  end

  def self.infantil_content_knowledge_area_ids
    @infantil_content_knowledge_area_ids ||= begin
      infantil_ids = KnowledgeArea
        .where(
          'description ILIKE ? OR description ILIKE ? OR description ILIKE ? OR description ILIKE ?',
          '%educação infantil%',
          '%educacao infantil%',
          '%campos de experiência%',
          '%campos de experiencia%'
        )
        .pluck(:id)

      (infantil_ids + knowledge_area_ids_with_grouper.to_a + knowledge_area_ids_with_fichas.to_a)
        .compact
        .uniq
        .to_set
    end
  end

  def self.knowledge_area_ids_with_fichas
    @knowledge_area_ids_with_fichas ||= Discipline
      .where(
        'description ILIKE ? OR description ILIKE ? OR description ~* ?',
        '%ficha conceitual%',
        '%ficha  conceitual%',
        '\beixo\s+(i{1,3}|iv|v)\s*-'
      )
      .distinct
      .pluck(:knowledge_area_id)
      .to_set
  end

  def self.knowledge_area_ids_with_grouper
    @knowledge_area_ids_with_grouper ||= Discipline.unscoped
      .where(grouper: true)
      .distinct
      .pluck(:knowledge_area_id)
      .to_set
  end

  def initialize(unity_id: nil, classroom_id: nil, teacher_id: nil, discipline_id: nil, start_date: nil, end_date: nil, school_year: nil, count_only: false, include_dates: false)
    @unity_id = unity_id
    @classroom_id = classroom_id
    @teacher_id = teacher_id
    @discipline_id = discipline_id
    @start_date = start_date || Date.current.beginning_of_year
    @end_date = end_date || Date.current
    @school_year = school_year || Date.current.year
    @count_only = count_only
    @include_dates = include_dates
  end

  def calculate
    results = []
    self.class.reset_pending_records_discipline_cache!
    self.class.knowledge_area_ids_with_grouper
    self.class.knowledge_area_ids_with_fichas
    self.class.infantil_content_knowledge_area_ids
    
    # Se foi passado um discipline_id e pode ser uma área de conhecimento (turma infantil),
    # verificar primeiro se a turma é infantil antes de buscar teacher_discipline_classrooms
    classroom = nil
    is_infantil = false
    
    if @classroom_id.present?
      classroom = Classroom.find_by(id: @classroom_id)
      is_infantil = classroom ? is_infantil_classroom?(classroom) : false
    end
    
    # Se for turma infantil (ou multisseriada com área de conhecimento) e foi passado knowledge_area_id,
    # processar diretamente sem depender de teacher_discipline_classrooms
    is_multigrade = classroom ? multigrade_infantil_fundamental_classroom?(classroom) : false
    is_pure_infantil = is_infantil && !is_multigrade
    infantil_knowledge_area_param = infantil_knowledge_area_param?(
      classroom, @teacher_id, @discipline_id
    )

    if @discipline_id.present? && @teacher_id.present? && @classroom_id.present? && classroom &&
       (is_pure_infantil || (is_multigrade && infantil_knowledge_area_param))
      unity = classroom.unity
      school_calendar = CurrentSchoolCalendarFetcher.new(unity, classroom, @school_year).fetch
      return results unless school_calendar

      @current_school_calendar = school_calendar
      @saturdays_mapping = nil

      steps_fetcher = StepsFetcher.new(classroom)
      steps = steps_fetcher.steps_by_date_range(@start_date, @end_date)

      if steps.blank?
        start_date = @start_date
        end_date = @end_date
      else
        start_date = [steps.map(&:start_at).min, @start_date].max
        end_date = [steps.map(&:end_at).max, @end_date].min
      end

      frequency_type_definer = FrequencyTypeDefiner.new(classroom, @teacher_id, nil, year: @school_year)
      frequency_type_definer.define!
      frequency_type = frequency_type_definer.frequency_type
      is_general_frequency = frequency_type == FrequencyTypes::GENERAL

      today = Date.current
      grade_id = classroom.grade_ids.first

      school_day_checker = SchoolDayChecker.new(school_calendar, start_date, grade_id, classroom.id, nil)
      all_school_days = school_day_checker.school_dates_between(start_date, end_date)
      all_school_days = add_saturdays_from_lesson_boards(all_school_days, start_date, end_date, classroom.id)

      knowledge_area_ids = if is_multigrade
                             infantil_knowledge_area_ids_for_classroom(classroom, @teacher_id)
                           else
                             KnowledgeArea.by_teacher(@teacher_id)
                                          .by_classroom_id(classroom.id)
                                          .pluck(:id)
                           end

      knowledge_area_ids = knowledge_area_ids.select { |id| id.to_s == @discipline_id.to_s }
      return results if knowledge_area_ids.blank?

      infantil_results = process_infantil_classroom(
        classroom, knowledge_area_ids, school_calendar, start_date, end_date,
        is_general_frequency, all_school_days, today, grade_id, @teacher_id
      )
      filter_excluded_discipline_results!(infantil_results)
      return infantil_results
    end
    
    # Agrupar por classroom para otimizar queries
    tdcs_by_classroom = teacher_discipline_classrooms.group_by { |tdc| tdc.classroom }
    
    tdcs_by_classroom.each do |classroom, tdcs|
      # Cachear dados comuns da turma
      unity = classroom.unity
      school_calendar = CurrentSchoolCalendarFetcher.new(unity, classroom, @school_year).fetch
      next unless school_calendar

      @current_school_calendar = school_calendar
      @saturdays_mapping = nil

      steps_fetcher = StepsFetcher.new(classroom)
      steps = steps_fetcher.steps_by_date_range(@start_date, @end_date)
      
      if steps.blank?
        start_date = @start_date
        end_date = @end_date
      else
        start_date = [steps.map(&:start_at).min, @start_date].max
        end_date = [steps.map(&:end_at).max, @end_date].min
      end

      # Obter frequency_type da turma
      # Usar o primeiro teacher_id para determinar o frequency_type (todos os professores da mesma turma têm o mesmo tipo)
      first_teacher_id = tdcs.first.teacher_id
      frequency_type_definer = FrequencyTypeDefiner.new(classroom, first_teacher_id, nil, year: @school_year)
      frequency_type_definer.define!
      frequency_type = frequency_type_definer.frequency_type
      is_general_frequency = frequency_type == FrequencyTypes::GENERAL

      today = Date.current
      grade_id = classroom.grade_ids.first

      # Calcular dias letivos UMA VEZ para todas as disciplinas da turma
      # Usar a primeira disciplina (geralmente todas têm as mesmas regras de calendário)
      first_discipline_id = tdcs.first.discipline_id
      school_day_checker = SchoolDayChecker.new(school_calendar, start_date, grade_id, classroom.id, first_discipline_id)
      all_school_days = school_day_checker.school_dates_between(start_date, end_date)
      
      # Adicionar sábados que estão no quadro de aulas, mesmo que não sejam dias letivos no calendário
      all_school_days = add_saturdays_from_lesson_boards(all_school_days, start_date, end_date, classroom.id)

      is_infantil = is_infantil_classroom?(classroom)
      is_multigrade = multigrade_infantil_fundamental_classroom?(classroom)

      if is_multigrade
        teacher_id = tdcs.first.teacher_id
        knowledge_area_ids = infantil_knowledge_area_ids_for_classroom(classroom, teacher_id)

        if @discipline_id.present? && infantil_knowledge_area_param?(classroom, teacher_id, @discipline_id)
          knowledge_area_ids = knowledge_area_ids.select { |id| id.to_s == @discipline_id.to_s }
        elsif @discipline_id.present?
          knowledge_area_ids = []
        end

        if knowledge_area_ids.present?
          results.concat(
            process_infantil_classroom(
              classroom, knowledge_area_ids, school_calendar, start_date, end_date,
              is_general_frequency, all_school_days, today, grade_id, teacher_id
            )
          )
        end

        non_infantil_ids = non_infantil_grade_ids(classroom)
        tdcs = tdcs.select { |tdc| non_infantil_ids.include?(tdc.grade_id) }

        infantil_ka_ids = infantil_knowledge_area_ids_for_classroom(classroom, teacher_id)
        if infantil_ka_ids.present?
          infantil_discipline_ids = Discipline.where(knowledge_area_id: infantil_ka_ids).pluck(:id)
          tdcs = tdcs.reject { |tdc| infantil_discipline_ids.include?(tdc.discipline_id) }
        end

        next if tdcs.blank?
      elsif is_infantil
        teacher_id = tdcs.first.teacher_id
        knowledge_area_ids = KnowledgeArea.by_teacher(teacher_id)
                                         .by_classroom_id(classroom.id)
                                         .pluck(:id)

        if @discipline_id.present?
          knowledge_area_ids = knowledge_area_ids.select { |id| id.to_s == @discipline_id.to_s }
        end

        results.concat(
          process_infantil_classroom(
            classroom, knowledge_area_ids, school_calendar, start_date, end_date,
            is_general_frequency, all_school_days, today, grade_id, teacher_id
          )
        )
        next
      end

      # Ignorar agrupadores (grouper), descritores (fichas conceituais) e eixos de áreas com group_descriptors
      tdcs = tdcs.reject { |tdc| excluded_discipline_for_pending_records?(tdc.discipline) }
      next if tdcs.blank?

      # Buscar weekdays em batch para todas as disciplinas (sempre necessário para conteúdos).
      # O turno do vínculo não filtra as datas pendentes: vale o quadro da turma inteira.
      discipline_ids = tdcs.map { |tdc| tdc.discipline_id }.uniq
      all_weekdays, discarded_weekdays = get_all_disciplines_weekdays(classroom.id, discipline_ids, nil)
      discipline_ids.each do |discipline_id|
        next if all_weekdays[discipline_id].present?

        direct_weekdays, direct_discarded = get_all_disciplines_weekdays(classroom.id, [discipline_id], nil)
        all_weekdays[discipline_id] = direct_weekdays[discipline_id] || []
        discarded_weekdays[discipline_id] = direct_discarded[discipline_id] || [] if discarded_weekdays[discipline_id].blank?
      end

      general_frequency_by_discipline = {}
      general_discipline_ids_by_teacher = Hash.new { |hash, key| hash[key] = [] }
      tdcs.group_by(&:discipline_id).each do |discipline_id, discipline_tdcs|
        sample = discipline_tdcs.first
        general = general_frequency_discipline?(classroom, sample.teacher_id, discipline_id)
        general_frequency_by_discipline[discipline_id] = general
        general_discipline_ids_by_teacher[sample.teacher_id] << discipline_id if general
      end
      has_general_frequency = general_frequency_by_discipline.value?(true)
      has_frequency_by_discipline = general_frequency_by_discipline.value?(false)

      # Para frequência geral, os dias são a união das aulas do professor na turma.
      teacher_weekdays_by_teacher = {}
      if has_general_frequency
        general_discipline_ids_by_teacher.each_key do |teacher_id|
          teacher_weekdays_by_teacher[teacher_id] = get_teacher_weekdays(classroom.id, [teacher_id], nil)
        end
      end

      # Buscar frequências e conteúdos em batch para todas as disciplinas (otimização)
      all_frequencies_by_discipline = {}

      # Frequências: buscar uma única vez por turma/disciplina (sem filtrar por professor)
      # Isso garante que registros de professores anteriores sejam considerados
      all_frequency_class_numbers = Hash.new { |hash, key| hash[key] = Hash.new { |dates, day| dates[day] = Set.new } }

      if has_general_frequency
        general_freq_rows = DailyFrequency
          .by_classroom_id(classroom.id)
          .general_frequency
          .by_frequency_date_between(start_date, end_date)
          .where('frequency_date <= ?', today)
          .pluck(:frequency_date, :period, :entry_type)

        regular_rows, makeup_entry_dates = split_general_frequency_rows(general_freq_rows)
        all_frequencies_by_discipline[:general] = regular_rows.map(&:first).to_set
        all_frequencies_by_discipline[:general_periods] = periods_by_date(regular_rows)
        all_frequencies_by_discipline[:general_makeup_entries] = makeup_entry_dates
      end

      if has_frequency_by_discipline
        by_discipline_ids = general_frequency_by_discipline.reject { |_id, general| general }.keys
        frequency_data = DailyFrequency
          .by_classroom_id(classroom.id)
          .where(discipline_id: by_discipline_ids)
          .by_frequency_date_between(start_date, end_date)
          .where('frequency_date <= ?', today)
          .pluck(:discipline_id, :frequency_date, :class_number)

        all_frequencies_by_discipline.merge!(
          frequency_data
            .group_by { |row| row[0] }
            .transform_values { |rows| rows.map { |row| row[1].to_date }.to_set }
        )
        frequency_data.each do |discipline_id, frequency_date, class_number|
          all_frequency_class_numbers[discipline_id][frequency_date.to_date] << class_number.to_i
        end
      end

      # Conteúdo por disciplina é da turma: o registro de qualquer professor
      # da mesma disciplina encerra a data, inclusive outro turno ou vínculo integral.
      content_data = DisciplineContentRecord
        .joins(:content_record)
        .where(content_records: { classroom_id: classroom.id })
        .where(discipline_id: discipline_ids)
        .where('content_records.record_date >= ? AND content_records.record_date <= ? AND content_records.record_date <= ?', start_date, end_date, today)
        .pluck(:discipline_id, 'content_records.teacher_id', 'content_records.record_date', 'content_records.entry_type', :class_number)

      all_contents_by_discipline_teacher = Hash.new { |hash, key| hash[key] = Hash.new { |dates, teacher_key| dates[teacher_key] = Set.new } }
      all_makeup_contents_by_discipline_teacher = Hash.new { |hash, key| hash[key] = Hash.new { |dates, teacher_key| dates[teacher_key] = Set.new } }
      all_max_class_numbers_by_discipline = Hash.new { |hash, key| hash[key] = {} }
      content_data.each do |discipline_id, content_teacher_id, record_date, entry_type, class_number|
        date = record_date.to_date
        all_contents_by_discipline_teacher[discipline_id][content_teacher_id] << date
        if entry_type.to_s == ContentRecordEntryTypes::MAKEUP
          all_makeup_contents_by_discipline_teacher[discipline_id][content_teacher_id] << date
        end
        quantity = class_number.to_i
        current = all_max_class_numbers_by_discipline[discipline_id][date].to_i
        all_max_class_numbers_by_discipline[discipline_id][date] = quantity if quantity > current
      end

      # Agrupar por disciplina para evitar duplicatas em turmas multisseriadas
      # Em turmas multisseriadas, o mesmo professor pode ter a mesma disciplina para diferentes séries
      # Queremos mostrar apenas uma vez por disciplina
      tdcs_by_discipline = tdcs.group_by { |tdc| tdc.discipline_id }
      shared_general_frequency_by_teacher = {}
      
      tdcs_by_discipline.each do |discipline_id, discipline_tdcs|
        # Usar o primeiro tdc da disciplina (todos têm a mesma disciplina, professor e turma)
        tdc = discipline_tdcs.first
        teacher = tdc.teacher
        discipline = tdc.discipline

        next if excluded_discipline_for_pending_records?(discipline)

        # Cada disciplina segue o próprio vínculo. A regra de avaliação por disciplina
        # continua valendo para todas, porque o definer devolve cedo nesse caso.
        is_general_frequency = general_frequency_by_discipline[discipline.id] == true
        recorded_content = all_contents_by_discipline_teacher[discipline.id]
        content_dates_for_slot = discipline_content_dates(recorded_content)
        makeup_content_dates = discipline_content_dates(all_makeup_contents_by_discipline_teacher[discipline.id])
        regular_content_dates = content_dates_for_slot - makeup_content_dates
        content_class_numbers = all_max_class_numbers_by_discipline[discipline.id]

        # Para frequências gerais, os dias são os do professor na turma.
        # Para frequência por dia, filtrar pelos weekdays da disciplina.
        # Para conteúdos: sempre filtrar por weekdays da disciplina
        discipline_weekdays = all_weekdays[discipline.id] || []
        discipline_discarded_weekdays = discarded_weekdays[discipline.id] || []
        
        # Se não encontrou weekdays na busca em batch, tentar buscar diretamente para esta disciplina
        if discipline_weekdays.empty?
          discipline_weekdays_direct, discipline_discarded_weekdays_direct = get_all_disciplines_weekdays(classroom.id, [discipline.id], nil)
          discipline_weekdays = discipline_weekdays_direct[discipline.id] || []
          discipline_discarded_weekdays = discipline_discarded_weekdays_direct[discipline.id] || []
        end
        
        # Mapear weekdays para números (0=domingo, 1=segunda, etc)
        weekday_numbers = discipline_weekdays.map do |wd|
          case wd
          when 'sunday' then 0
          when 'monday' then 1
          when 'tuesday' then 2
          when 'wednesday' then 3
          when 'thursday' then 4
          when 'friday' then 5
          when 'saturday' then 6
          end
        end.compact
        
        # Mapear weekdays excluídos para números
        discarded_weekday_numbers = discipline_discarded_weekdays.map do |wd|
          case wd
          when 'sunday' then 0
          when 'monday' then 1
          when 'tuesday' then 2
          when 'wednesday' then 3
          when 'thursday' then 4
          when 'friday' then 5
          when 'saturday' then 6
          end
        end.compact
        
        # Obter weekdays do professor específico para frequência geral
        current_teacher_weekdays = is_general_frequency ? (teacher_weekdays_by_teacher[teacher.id] || []) : []
        teacher_frequency_weekday_numbers = if is_general_frequency
          weekday_names_to_numbers(current_teacher_weekdays)
        else
          weekday_numbers
        end
        
        # Sem weekdays no ativo nem no arquivado: fallback por lançamentos existentes
        if discipline_weekdays.empty? && discipline_discarded_weekdays.empty?
          # Verificar se há frequências ou conteúdos registrados para esta disciplina
          # IMPORTANTE: Verificar ANTES de calcular school_days, mas DEPOIS de all_frequencies_by_discipline ser calculado
          frequency_dates_set_for_check = if is_general_frequency
            all_frequencies_by_discipline[:general] || Set.new
          else
            all_frequencies_by_discipline[discipline.id] || Set.new
          end
          
          content_dates_set_for_check = content_dates_for_slot
          
          # Se não encontrou no batch, buscar diretamente para esta disciplina
          if frequency_dates_set_for_check.empty? && !is_general_frequency
            frequency_dates_set_for_check = DailyFrequency
              .by_classroom_id(classroom.id)
              .where(discipline_id: discipline.id)
              .by_frequency_date_between(start_date, end_date)
              .where('frequency_date <= ?', today)
              .pluck(:frequency_date)
              .map(&:to_date)
              .to_set
          end
          
          if content_dates_set_for_check.empty?
            content_dates_set_for_check = DisciplineContentRecord
              .joins(:content_record)
              .where(content_records: { classroom_id: classroom.id })
              .where(discipline_id: discipline.id)
              .where('content_records.record_date >= ? AND content_records.record_date <= ? AND content_records.record_date <= ?', start_date, end_date, today)
              .pluck('content_records.record_date')
              .map(&:to_date)
              .to_set
          end
          
          has_recorded_frequencies = frequency_dates_set_for_check.any?
          has_recorded_contents = content_dates_set_for_check.any?
          
          # Se há frequências ou conteúdos registrados, usar todos os dias letivos como fallback
          # Isso garante que não perdemos pendências quando há um problema na busca de weekdays
          if has_recorded_frequencies || has_recorded_contents
            school_days_for_content = all_school_days
            school_days_for_frequency = all_school_days
          else
            # Se não há registros e não há weekdays, não há pendências
            school_days_for_content = []
            school_days_for_frequency = []
          end
        else
          # data <= arquivamento (até quando funcionou) => arquivado; depois => ativo
          archive_date = lessons_board_archive_date(classroom.id)
          school_days_for_content = school_days_by_board_archive_date(
            all_school_days, weekday_numbers, discarded_weekday_numbers, archive_date
          )
          if is_general_frequency
            teacher_weekday_numbers = current_teacher_weekdays.map do |wd|
              case wd
              when 'sunday' then 0
              when 'monday' then 1
              when 'tuesday' then 2
              when 'wednesday' then 3
              when 'thursday' then 4
              when 'friday' then 5
              when 'saturday' then 6
              end
            end.compact
            school_days_for_frequency = teacher_weekday_numbers.any? ? all_school_days.select { |date| teacher_weekday_numbers.include?(get_equivalent_weekday_number(date)) } : []
          else
            school_days_for_frequency = school_days_for_content
          end
        end
        
        # Obter dias que estão em quadros excluídos
        # IMPORTANTE: Para sábados mapeados, usar o dia equivalente ao invés do próprio sábado
        school_days_discarded = all_school_days.select { |date| discarded_weekday_numbers.include?(get_equivalent_weekday_number(date)) }
        optional_holiday_makeup_dates = Set.new

        # Obter frequências registradas (usar dados já carregados em batch)
        if @count_only
          # Modo otimizado: usar dados já carregados em batch
          if is_general_frequency
            frequency_dates_set = all_frequencies_by_discipline[:general] || Set.new
          else
            frequency_dates_set = all_frequencies_by_discipline[discipline.id] || Set.new
          end

          content_dates_set = content_dates_for_slot

          # Calcular pendências baseado apenas no quadro ativo.
          # Frequência por disciplina já considera o lançamento da própria disciplina.
          pending_frequency_dates = school_days_for_frequency.select { |date| date <= today && !frequency_dates_set.include?(date) }.to_a
          pending_content_dates = school_days_for_content.select { |date| date <= today && !regular_content_dates.include?(date) }.to_a
          
          # Incluir registros que estão em dias de quadro excluído, mesmo que também estejam no quadro ativo
          # Isso permite compensar pendências quando há registro em um dia que está em ambos os quadros
          frequency_dates_in_discarded = frequency_dates_set.select { |date| school_days_discarded.include?(date) }
          
          # Para cada data pendente do quadro ativo, verificar se há registro do quadro excluído na mesma semana
          # IMPORTANTE: Só remover se realmente houver um registro em um quadro excluído que compense a pendência
          removed_frequency_count = 0
          # Só verificar compensação se houver registros em quadros excluídos
          if frequency_dates_in_discarded.any? && discarded_weekday_numbers.any?
            pending_frequency_dates.reject! do |pending_date|
              has_discarded_in_same_week = has_record_in_same_week_from_discarded_board?(
                pending_date, 
                frequency_dates_in_discarded.to_a, 
                school_days_discarded, 
                classroom, 
                discipline, 
                is_general_frequency, 
                today,
                discarded_weekday_numbers
              )
              if has_discarded_in_same_week
                pending_week = get_week_number(pending_date)
                removed_frequency_count += 1
              end
              has_discarded_in_same_week
            end
          end
          
          # Identificar registros em datas de quadro excluído
          # Incluir registros que estão em dias de quadro excluído, mesmo que também estejam no quadro ativo
          content_dates_in_discarded = content_dates_set.select { |date| school_days_discarded.include?(date) }
          
          # Para cada data pendente do quadro ativo, verificar se há registro do quadro excluído na mesma semana
          # IMPORTANTE: Só remover se realmente houver um registro em um quadro excluído que compense a pendência
          removed_content_count = 0
          # Só verificar compensação se houver registros em quadros excluídos
          if content_dates_in_discarded.any? && discarded_weekday_numbers.any?
            pending_content_dates.reject! do |pending_date|
              has_discarded_in_same_week = has_content_record_in_same_week_from_discarded_board?(
                pending_date, 
                content_dates_in_discarded.to_a, 
                school_days_discarded, 
                classroom, 
                discipline, 
                today,
                discarded_weekday_numbers
              )
              if has_discarded_in_same_week
                pending_week = get_week_number(pending_date)
                removed_content_count += 1
              end
              has_discarded_in_same_week
            end
          end
          
          # Filtrar sábados pendentes baseado em eventos cadastrados
          pending_frequency_dates = filter_saturdays_by_events(pending_frequency_dates, classroom, school_calendar)
          pending_content_dates = filter_saturdays_by_events(pending_content_dates, classroom, school_calendar)

          # Excluir datas de falta do professor (aula não realizada) e incluir datas de reposição
          apply_teacher_absences!(
            pending_frequency_dates, pending_content_dates,
            classroom, discipline, teacher, start_date, end_date, today,
            frequency_dates_set: frequency_dates_set,
            content_dates_set: content_dates_set
          )
          holiday_pending = apply_optional_holiday_pending!(
            pending_frequency_dates, pending_content_dates,
            classroom, discipline_tdcs.first.period, start_date, end_date, today,
            school_days_for_frequency: school_days_for_frequency,
            school_days_for_content: school_days_for_content,
            makeup_content_dates: makeup_content_dates,
            content_class_numbers: content_class_numbers,
            discipline_id: discipline.id,
            frequency_dates_set: frequency_dates_set,
            frequency_class_numbers: is_general_frequency ? nil : all_frequency_class_numbers[discipline.id],
            content_dates_set: content_dates_set,
            frequency_weekday_numbers: teacher_frequency_weekday_numbers,
            content_weekday_numbers: weekday_numbers,
            discarded_weekday_numbers: discarded_weekday_numbers
          )
        else
          # Modo completo: buscar todas as datas (sem filtrar por professor)
          frequency_class_numbers = nil
          if is_general_frequency
            frequencies = DailyFrequency
              .by_classroom_id(classroom.id)
              .general_frequency
              .by_frequency_date_between(start_date, end_date)
              .pluck(:frequency_date, :entry_type)
              .each_with_object([]) do |(frequency_date, entry_type), regular_dates|
                next if frequency_entry_closes_neither?(entry_type)
                next if frequency_entry_is_makeup?(entry_type)

                regular_dates << frequency_date.to_date
              end
          else
            frequency_rows = DailyFrequency
              .by_classroom_id(classroom.id)
              .by_discipline_id(discipline.id)
              .by_frequency_date_between(start_date, end_date)
              .pluck(:frequency_date, :class_number)
            frequencies = frequency_rows.map { |frequency_date, _class_number| frequency_date.to_date }
            frequency_class_numbers = Hash.new { |dates, day| dates[day] = Set.new }
            frequency_rows.each do |frequency_date, class_number|
              frequency_class_numbers[frequency_date.to_date] << class_number.to_i
            end
          end

          content_records = content_dates_for_slot.to_a

          # Calcular dias pendentes baseado apenas no quadro ativo
          pending_frequency_dates = (school_days_for_frequency - frequencies).select { |date| date <= today }
          pending_content_dates = school_days_for_content.select { |date| date <= today && !regular_content_dates.include?(date) }
          
          # Identificar registros em datas de quadro excluído
          # Identificar registros em datas de quadro excluído
          # Incluir registros que estão em dias de quadro excluído, mesmo que também estejam no quadro ativo
          frequency_dates_in_discarded = frequencies.select { |date| school_days_discarded.include?(date) }
    
          # Para cada data pendente do quadro ativo, verificar se há registro do quadro excluído na mesma semana
          removed_frequency_count = 0
          pending_frequency_dates.reject! do |pending_date|
            has_discarded_in_same_week = has_record_in_same_week_from_discarded_board?(
              pending_date, 
              frequency_dates_in_discarded.to_a, 
              school_days_discarded, 
              classroom, 
              discipline, 
              is_general_frequency, 
              today,
              discarded_weekday_numbers
            )
            if has_discarded_in_same_week
              pending_week = get_week_number(pending_date)
              removed_frequency_count += 1
            end
            has_discarded_in_same_week
          end
          
          # Identificar registros em datas de quadro excluído
          # Incluir registros que estão em dias de quadro excluído, mesmo que também estejam no quadro ativo
          content_dates_in_discarded = content_records.select { |date| school_days_discarded.include?(date) }
          
          # Para cada data pendente do quadro ativo, verificar se há registro do quadro excluído na mesma semana
          removed_content_count = 0
          pending_content_dates.reject! do |pending_date|
            has_discarded_in_same_week = has_content_record_in_same_week_from_discarded_board?(
              pending_date, 
              content_dates_in_discarded.to_a, 
              school_days_discarded, 
              classroom, 
              discipline, 
              today,
              discarded_weekday_numbers
            )
            if has_discarded_in_same_week
              pending_week = get_week_number(pending_date)
              removed_content_count += 1
            end
            has_discarded_in_same_week
          end
          
          # Filtrar sábados pendentes baseado em eventos cadastrados
          pending_frequency_dates = filter_saturdays_by_events(pending_frequency_dates, classroom, school_calendar)
          pending_content_dates = filter_saturdays_by_events(pending_content_dates, classroom, school_calendar)

          # Excluir datas de falta do professor (aula não realizada) e incluir datas de reposição
          apply_teacher_absences!(
            pending_frequency_dates, pending_content_dates,
            classroom, discipline, teacher, start_date, end_date, today,
            frequency_dates_set: frequencies,
            content_dates_set: content_records
          )
          holiday_pending = apply_optional_holiday_pending!(
            pending_frequency_dates, pending_content_dates,
            classroom, discipline_tdcs.first.period, start_date, end_date, today,
            school_days_for_frequency: school_days_for_frequency,
            school_days_for_content: school_days_for_content,
            makeup_content_dates: makeup_content_dates,
            content_class_numbers: content_class_numbers,
            discipline_id: discipline.id,
            frequency_dates_set: frequencies,
            frequency_class_numbers: frequency_class_numbers,
            content_dates_set: content_records,
            frequency_weekday_numbers: teacher_frequency_weekday_numbers,
            content_weekday_numbers: weekday_numbers,
            discarded_weekday_numbers: discarded_weekday_numbers
          )
        end

        optional_holiday_makeup_dates = holiday_pending[:makeups]
        frequency_groups = holiday_pending[:groups][:frequency]
        content_groups = holiday_pending[:groups][:content]
        regular_pending_frequency_dates = holiday_pending[:regular_frequency]
        regular_pending_content_dates = holiday_pending[:regular_content]

        if is_general_frequency
          shared_general_frequency = shared_general_frequency_by_teacher[teacher.id] ||= build_shared_general_pending_frequency(
            classroom: classroom,
            teacher: teacher,
            discipline: discipline,
            teacher_weekdays: (general_discipline_ids_by_teacher[teacher.id] || []).flat_map { |id| all_weekdays[id] || [] }.uniq,
            discarded_weekday_names: (general_discipline_ids_by_teacher[teacher.id] || []).flat_map { |id| discarded_weekdays[id] || [] }.uniq,
            all_school_days: all_school_days,
            general_freq_dates: all_frequencies_by_discipline[:general] || Set.new,
            general_makeup_entries: all_frequencies_by_discipline[:general_makeup_entries] || Set.new,
            general_freq_periods: all_frequencies_by_discipline[:general_periods] || {},
            general_discipline_ids: general_discipline_ids_by_teacher[teacher.id] || [],
            start_date: start_date,
            end_date: end_date,
            today: today,
            school_calendar: school_calendar
          )
          pending_frequency_dates = shared_general_frequency[:dates].dup
          optional_holiday_makeup_dates.merge(shared_general_frequency[:makeups])
          frequency_groups = shared_general_frequency[:groups]
          regular_pending_frequency_dates = shared_general_frequency[:regular_dates]
        end

        frequency_labels = OptionalHoliday.format_pending_dates(
          pending_frequency_dates,
          groups: frequency_groups,
          regular_dates: regular_pending_frequency_dates,
          makeup_dates: optional_holiday_makeup_dates
        )
        content_labels = OptionalHoliday.format_pending_dates(
          pending_content_dates,
          groups: content_groups,
          regular_dates: regular_pending_content_dates,
          makeup_dates: optional_holiday_makeup_dates
        )
        pending_frequency_count = frequency_labels.size
        pending_content_count = content_labels.size

        # Calcular carga horária total (usar school_days_for_content para cálculo)
        # Para turmas multisseriadas, usar o período do primeiro tdc (ou calcular a média se necessário)
        # Mas como estamos agrupando por disciplina, usar o período do primeiro tdc é suficiente
        period_for_calculation = discipline_tdcs.first.period
        weekly_hours = calculate_weekly_hours(classroom.id, discipline.id, period_for_calculation)
        weeks_in_period = calculate_weeks_in_period(start_date, end_date, school_days_for_content)
        total_workload = weekly_hours * weeks_in_period

        result = {
          teacher_id: teacher.id,
          teacher_name: teacher.name,
          discipline_id: discipline.id,
          discipline_name: discipline.to_s,
          classroom_id: classroom.id,
          classroom_name: classroom.description,
          unity_id: unity.id,
          unity_name: unity.name,
          period: period_for_calculation,
          total_workload: total_workload,
          in_lessons_board: discipline_weekdays.any?,
          frequency_by_discipline: !is_general_frequency,
          pending_frequency_count: pending_frequency_count,
          pending_content_count: pending_content_count
        }
        
        # Incluir datas quando não for count_only ou quando include_dates (evita chamada /dates no frontend)
        if !@count_only || @include_dates
          result[:pending_frequency_dates] = pending_frequency_dates.sort
          result[:pending_content_dates] = pending_content_dates.sort
          result[:pending_frequency_labels] = frequency_labels
          result[:pending_content_labels] = content_labels
          result[:optional_holiday_makeup_dates] = optional_holiday_makeup_dates.to_a
          result[:optional_holiday_frequency_groups] = frequency_groups
          result[:optional_holiday_content_groups] = content_groups
          result[:regular_pending_frequency_dates] = regular_pending_frequency_dates
          result[:regular_pending_content_dates] = regular_pending_content_dates
        end
        
        results << result
      end
    end

    filter_excluded_discipline_results!(results)
    results
  end

  private

  # Remove das pendências as datas em que o professor faltou (aula não realizada)
  # e adiciona as datas de reposição como pendência (apenas as que ainda não têm frequência/conteúdo registrados)
  def apply_teacher_absences!(pending_frequency_dates, pending_content_dates,
                              classroom, discipline, teacher, start_date, end_date, today,
                              frequency_dates_set: nil, content_dates_set: nil)
    absence_dates = TeacherAbsence.absence_dates_for(
      classroom_id: classroom.id,
      discipline_id: discipline.id,
      teacher_id: teacher.id,
      start_date: start_date,
      end_date: end_date,
      class_number: nil,
      unity_id: classroom.unity_id
    )
    make_up_dates = TeacherAbsence.make_up_dates_for(
      classroom_id: classroom.id,
      discipline_id: discipline.id,
      teacher_id: teacher.id,
      start_date: start_date,
      end_date: end_date,
      class_number: nil,
      unity_id: classroom.unity_id
    )
    make_up_to_add = make_up_dates.select { |d| d <= today }

    pending_frequency_dates.reject! { |d| absence_dates.include?(d) }
    pending_content_dates.reject! { |d| absence_dates.include?(d) }

    # Só inclui data de reposição como pendente se ainda não tiver frequência/conteúdo registrados
    freq_set = frequency_dates_set || []
    content_set = content_dates_set || []
    make_up_to_add.each do |d|
      pending_frequency_dates << d unless pending_frequency_dates.include?(d) || freq_set.include?(d)
      pending_content_dates << d unless pending_content_dates.include?(d) || content_set.include?(d)
    end
    pending_frequency_dates.sort!
    pending_content_dates.sort!
  end

  def apply_optional_holiday_pending!(pending_frequency_dates, pending_content_dates,
                                      classroom, period, start_date, end_date, today,
                                      school_days_for_frequency:, school_days_for_content:,
                                      makeup_content_dates:, **options)
    regular_frequency = pending_dates_on_school_days(pending_frequency_dates, school_days_for_frequency)
    regular_content = pending_dates_on_school_days(pending_content_dates, school_days_for_content)
    groups = { frequency: [], content: [] }
    makeups = apply_optional_holidays!(
      pending_frequency_dates,
      pending_content_dates,
      classroom,
      period,
      start_date,
      end_date,
      today,
      makeup_groups: groups,
      content_school_days: school_days_for_content,
      makeup_content_dates: makeup_content_dates,
      frequency_school_days: school_days_for_frequency,
      **options
    )
    {
      makeups: makeups,
      groups: groups,
      regular_frequency: regular_frequency,
      regular_content: regular_content
    }
  end

  # A foto da aula normal é tirada antes da reposição entrar na lista.
  # apply_optional_holidays! acrescenta as datas de reposição nas próprias listas.
  def pending_dates_on_school_days(pending_dates, school_days)
    school_day_set = Array(school_days).map(&:to_date).to_set
    pending_dates.select { |date| school_day_set.include?(date.to_date) }
  end

  # Remove o ponto facultativo das pendências e inclui a reposição apenas para
  # disciplinas/áreas que tinham aula no dia da semana do ponto facultativo.
  def apply_optional_holidays!(pending_frequency_dates, pending_content_dates,
                               classroom, period, start_date, end_date, today,
                               frequency_dates_set: nil, content_dates_set: nil,
                               frequency_weekday_numbers: nil, content_weekday_numbers: nil,
                               discarded_weekday_numbers: [],
                               makeup_groups: nil, content_school_days: nil, makeup_content_dates: nil,
                               content_class_numbers: nil, discipline_id: nil,
                               frequency_class_numbers: nil, frequency_school_days: nil,
                               general_makeup_dates: nil)
    holiday_dates = OptionalHoliday.holiday_dates_for(
      classroom: classroom,
      start_date: start_date,
      end_date: end_date,
      period: period,
      unity_id: classroom.unity_id
    )
    makeup_entries = OptionalHoliday.make_up_entries_for(
      classroom: classroom,
      start_date: start_date,
      end_date: end_date,
      period: period,
      unity_id: classroom.unity_id
    )

    pending_frequency_dates.reject! { |date| holiday_dates.include?(date) }
    pending_content_dates.reject! { |date| holiday_dates.include?(date) }

    freq_set = frequency_dates_set || []
    content_set = content_dates_set || []
    content_weekdays = Array(content_weekday_numbers)
    frequency_weekdays = frequency_weekday_numbers.nil? ? content_weekdays : Array(frequency_weekday_numbers)
    discarded_weekdays = Array(discarded_weekday_numbers)
    archive_date = lessons_board_archive_date(classroom.id)
    applicable_makeups = Set.new
    makeup_groups ||= {}
    makeup_groups[:frequency] ||= []
    makeup_groups[:content] ||= []
    school_days = Array(content_school_days).map(&:to_date).to_set
    frequency_school_day_set = Array(frequency_school_days || content_school_days).map(&:to_date).to_set
    makeup_recorded = Array(makeup_content_dates).map(&:to_date).to_set
    class_numbers = content_class_numbers || {}

    makeup_entries.group_by { |entry| entry[:holiday_date] }.each do |holiday_date, entries|
      add_to_frequency = optional_holiday_applies_to_weekdays?(
        holiday_date, frequency_weekdays, discarded_weekdays, archive_date
      )
      add_to_content = optional_holiday_applies_to_weekdays?(
        holiday_date, content_weekdays, discarded_weekdays, archive_date
      )
      next unless add_to_frequency || add_to_content

      dates = entries.map { |entry| entry[:make_up_date] }.uniq
      frequency_done = optional_holiday_makeup_frequency_done?(
        dates,
        classroom: classroom,
        discipline_id: discipline_id,
        freq_set: freq_set,
        frequency_class_numbers: frequency_class_numbers,
        frequency_school_days: frequency_school_day_set,
        general_makeup_dates: general_makeup_dates
      )
      content_done = dates.any? do |makeup_date|
        optional_holiday_makeup_content_recorded?(makeup_date, content_set, makeup_recorded, school_days) ||
          makeup_covered_by_doubled_classes?(makeup_date, school_days, class_numbers, classroom, discipline_id)
      end
      frequency_shown = []
      content_shown = []

      dates.each do |makeup_date|
        next if makeup_date > today

        applicable_makeups << makeup_date
        if add_to_frequency && !frequency_done
          school_day = frequency_school_day_set.include?(makeup_date.to_date)
          already_closed = !school_day && freq_set.include?(makeup_date)
          unless already_closed
            pending_frequency_dates << makeup_date unless pending_frequency_dates.include?(makeup_date)
            frequency_shown << makeup_date
          end
        end
        if add_to_content && !content_done
          school_day = school_days.include?(makeup_date)
          already_closed = !school_day && content_set.include?(makeup_date)
          unless already_closed
            pending_content_dates << makeup_date unless pending_content_dates.include?(makeup_date)
            content_shown << makeup_date
          end
        end
      end

      if frequency_shown.any?
        makeup_groups[:frequency] << { holiday_date: holiday_date.to_date, dates: frequency_shown.uniq.sort }
      end
      if content_shown.any?
        makeup_groups[:content] << { holiday_date: holiday_date.to_date, dates: content_shown.uniq.sort }
      end
    end

    pending_frequency_dates.sort!
    pending_content_dates.sort!
    applicable_makeups
  end

  def optional_holiday_makeup_frequency_done?(dates, classroom:, discipline_id:, freq_set:,
                                              frequency_class_numbers:, frequency_school_days:,
                                              general_makeup_dates:)
    if !general_makeup_dates.nil?
      done = general_makeup_dates.respond_to?(:include?) ? general_makeup_dates : Array(general_makeup_dates)
      return dates.any? { |date| done.include?(date.to_date) }
    end

    return dates.any? { |date| freq_set.include?(date) } if frequency_class_numbers.nil? || discipline_id.blank?
    return false if dates.none? { |date| freq_set.include?(date) }

    dates.any? do |date|
      next false unless freq_set.include?(date)

      discipline_makeup_frequency_recorded?(
        date,
        classroom: classroom,
        discipline_id: discipline_id,
        frequency_class_numbers: frequency_class_numbers,
        school_day: frequency_school_days.include?(date.to_date)
      )
    end
  end

  def discipline_makeup_frequency_recorded?(date, classroom:, discipline_id:, frequency_class_numbers:, school_day:)
    @discipline_makeup_frequency_cache ||= {}
    key = [classroom.id, discipline_id, date.to_date]
    return @discipline_makeup_frequency_cache[key] if @discipline_makeup_frequency_cache.key?(key)

    recorded = frequency_class_numbers[date.to_date] || frequency_class_numbers[date] || []
    result = DailyFrequencyLessonNumbers.makeup_recorded?(
      classroom: classroom,
      discipline_id: discipline_id,
      date: date,
      recorded_numbers: recorded,
      school_day: school_day
    )
    @discipline_makeup_frequency_cache[key] = result.nil? ? true : result
  end

  def split_general_frequency_rows(rows)
    regular_rows = []
    makeup_dates = Set.new
    Array(rows).each do |date, period, entry_type|
      next if date.blank?

      day = date.to_date
      if frequency_entry_is_makeup?(entry_type)
        makeup_dates << day
      elsif frequency_entry_closes_neither?(entry_type)
        next
      else
        regular_rows << [day, period]
      end
    end
    [regular_rows, makeup_dates]
  end

  def frequency_entry_is_makeup?(entry_type)
    entry_type.to_s == ContentRecordEntryTypes::MAKEUP
  end

  def frequency_entry_closes_neither?(entry_type)
    entry_type.to_s == ContentRecordEntryTypes::EXTRA_ACTIVITY
  end

  def general_makeup_dates_for(entry_dates, regular_dates, school_days)
    school = Array(school_days).map(&:to_date).to_set
    dates = Array(entry_dates).map(&:to_date).to_set
    Array(regular_dates).each do |date|
      day = date.to_date
      dates << day unless school.include?(day)
    end
    dates
  end

  def optional_holiday_makeup_content_recorded?(date, content_set, makeup_recorded, school_days)
    return false unless content_set.include?(date)
    return makeup_recorded.include?(date) if school_days.include?(date)

    true
  end

  # No dia que já tem aula, um conteúdo com o dobro das aulas do quadro cobre a reposição.
  def makeup_covered_by_doubled_classes?(date, school_days, class_numbers, classroom, discipline_id)
    return false if discipline_id.blank? || classroom.blank?
    return false unless school_days.include?(date.to_date)

    recorded = class_numbers[date.to_date].to_i
    return false unless recorded.positive?

    board = lessons_board_count_for(classroom.id, discipline_id, date)
    return false unless board.positive?

    recorded >= board * 2
  end

  def lessons_board_count_for(classroom_id, discipline_id, date)
    @lessons_board_counts ||= {}
    key = [classroom_id, discipline_id, date.to_date]
    return @lessons_board_counts[key] if @lessons_board_counts.key?(key)

    @lessons_board_counts[key] = LessonBoardsFetcher.new(nil).count_lessons(
      classroom_id,
      discipline_id,
      date.to_date
    ).to_i
  end

  def optional_holiday_applies_to_weekdays?(date, active_weekdays, archived_weekdays, archive_date)
    school_days_by_board_archive_date(
      [date],
      Array(active_weekdays),
      Array(archived_weekdays),
      archive_date
    ).present?
  end

  def general_frequency_discipline?(classroom, teacher_id, discipline_id)
    definer = FrequencyTypeDefiner.new(
      classroom,
      teacher_id,
      nil,
      year: @school_year,
      discipline_id: discipline_id
    )
    definer.define!
    definer.frequency_type == FrequencyTypes::GENERAL
  end

  # Uma lista só para todas as disciplinas de frequência geral do professor.
  # O dia continua pendente enquanto faltar a frequência do turno em que ele tem aula.
  def build_shared_general_pending_frequency(classroom:, teacher:, discipline:, teacher_weekdays:,
                                             discarded_weekday_names:, all_school_days:, general_freq_dates:,
                                             general_makeup_entries: Set.new,
                                             general_freq_periods: nil, general_discipline_ids:, start_date:,
                                             end_date:, today:, school_calendar:)
    teacher_weekday_numbers = weekday_names_to_numbers(teacher_weekdays)
    discarded_weekday_numbers = weekday_names_to_numbers(discarded_weekday_names)
    frequency_dates = general_freq_dates || Set.new
    periods_by_date = general_freq_periods || frequency_dates.each_with_object({}) { |date, hash| hash[date.to_date] = [nil] }
    required_periods = teacher_frequency_periods(classroom, teacher, general_discipline_ids)

    school_days_for_frequency = if teacher_weekday_numbers.any?
                                  all_school_days.select { |date| teacher_weekday_numbers.include?(get_equivalent_weekday_number(date)) }
                                elsif frequency_dates.any?
                                  all_school_days
                                else
                                  []
                                end

    pending_frequency_dates = school_days_for_frequency.select do |date|
      date <= today && !general_frequency_complete?(date, required_periods, periods_by_date)
    end
    school_days_discarded = all_school_days.select { |date| discarded_weekday_numbers.include?(get_equivalent_weekday_number(date)) }
    frequency_dates_in_discarded = frequency_dates.select { |date| school_days_discarded.include?(date) }

    if frequency_dates_in_discarded.any? && discarded_weekday_numbers.any?
      pending_frequency_dates.reject! do |pending_date|
        has_record_in_same_week_from_discarded_board?(
          pending_date,
          frequency_dates_in_discarded.to_a,
          school_days_discarded,
          classroom,
          discipline,
          true,
          today,
          discarded_weekday_numbers
        )
      end
    end

    pending_frequency_dates = filter_saturdays_by_events(pending_frequency_dates, classroom, school_calendar)

    absence_dates = TeacherAbsence.absence_dates_for(
      classroom_id: classroom.id,
      discipline_id: nil,
      teacher_id: teacher.id,
      start_date: start_date,
      end_date: end_date,
      class_number: nil,
      unity_id: classroom.unity_id
    )
    make_up_dates = TeacherAbsence.make_up_dates_for(
      classroom_id: classroom.id,
      discipline_id: nil,
      teacher_id: teacher.id,
      start_date: start_date,
      end_date: end_date,
      class_number: nil,
      unity_id: classroom.unity_id
    )
    Array(general_discipline_ids).each do |discipline_id|
      absence_dates.merge(
        TeacherAbsence.absence_dates_for(
          classroom_id: classroom.id,
          discipline_id: discipline_id,
          teacher_id: teacher.id,
          start_date: start_date,
          end_date: end_date,
          class_number: nil,
          unity_id: classroom.unity_id
        )
      )
      make_up_dates.merge(
        TeacherAbsence.make_up_dates_for(
          classroom_id: classroom.id,
          discipline_id: discipline_id,
          teacher_id: teacher.id,
          start_date: start_date,
          end_date: end_date,
          class_number: nil,
          unity_id: classroom.unity_id
        )
      )
    end

    pending_frequency_dates.reject! { |date| absence_dates.include?(date) }
    make_up_dates.each do |date|
      next if date > today
      next if pending_frequency_dates.include?(date) || frequency_dates.include?(date)

      pending_frequency_dates << date
    end
    pending_frequency_dates.sort!

    regular_dates = pending_frequency_dates.select { |date| school_days_for_frequency.include?(date) }
    groups = { frequency: [], content: [] }
    makeup_dates = apply_optional_holidays!(
      pending_frequency_dates,
      [],
      classroom,
      classroom.period,
      start_date,
      end_date,
      today,
      frequency_dates_set: frequency_dates,
      content_dates_set: [],
      frequency_weekday_numbers: teacher_weekday_numbers,
      content_weekday_numbers: [],
      discarded_weekday_numbers: discarded_weekday_numbers,
      makeup_groups: groups,
      content_school_days: school_days_for_frequency,
      frequency_school_days: school_days_for_frequency,
      general_makeup_dates: general_makeup_dates_for(
        general_makeup_entries,
        frequency_dates,
        school_days_for_frequency
      )
    )

    { dates: pending_frequency_dates, makeups: makeup_dates, groups: groups[:frequency], regular_dates: regular_dates }
  end

  def periods_by_date(rows)
    Array(rows).each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(date, period), hash|
      next if date.blank?

      hash[date.to_date] << period
    end
  end

  def specific_teacher_periods(periods)
    Array(periods).map(&:to_i).select { |period| period.positive? && period != Periods::FULL.to_i }.uniq
  end

  # Registro de conteúdo por disciplina vale para a turma inteira.
  # Outro professor da mesma disciplina, em qualquer turno, encerra a data.
  def discipline_content_dates(dates_by_teacher)
    content_dates_for_teachers(dates_by_teacher, dates_by_teacher.keys)
  end

  def content_dates_for_teachers(dates_by_teacher, teacher_ids)
    dates = Set.new
    Array(teacher_ids).each do |teacher_id|
      dates.merge(dates_by_teacher[teacher_id] || [])
    end
    dates
  end

  def teacher_frequency_periods(classroom, teacher, discipline_ids)
    by_weekday = teacher_lesson_periods_by_weekday(classroom, teacher, discipline_ids)
    fallback = TeacherDisciplineClassroom.where(
      classroom_id: classroom.id,
      teacher_id: teacher.id,
      discipline_id: discipline_ids,
      active: true
    ).pluck(:period)
    fallback = specific_teacher_periods(fallback)
    { by_weekday: by_weekday, fallback: fallback }
  end

  def teacher_lesson_periods_by_weekday(classroom, teacher, discipline_ids)
    return {} if classroom.blank? || teacher.blank? || Array(discipline_ids).blank?

    rows = LessonsBoardLessonWeekday
      .joins(lessons_board_lesson: [lessons_board: [classrooms_grade: :classroom]])
      .joins(:teacher_discipline_classroom)
      .where(classrooms: { id: classroom.id })
      .where(teacher_discipline_classrooms: {
        teacher_id: teacher.id,
        discipline_id: discipline_ids,
        active: true,
        discarded_at: nil
      })
      .where('lessons_boards.discarded_at IS NULL')
      .where.not(weekday: nil)
    rows = rows.where(classrooms: { year: @school_year }) if @school_year.present?

    rows.distinct.pluck(:weekday, 'lessons_boards.period').each_with_object({}) do |(weekday, period), result|
      number = weekday_names_to_numbers([weekday]).first
      next if number.nil?

      period_value = period.to_i
      next unless period_value.positive? && period_value != Periods::FULL.to_i

      result[number] ||= []
      result[number] << period_value unless result[number].include?(period_value)
    end
  end

  def general_frequency_complete?(date, required_periods, periods_by_date)
    recorded = Array(periods_by_date[date.to_date])
    return false if recorded.empty?

    weekday = get_equivalent_weekday_number(date)
    required = Array(required_periods[:by_weekday][weekday])
    required = required_periods[:fallback] if required.blank?
    required = specific_teacher_periods(required)
    return true if recorded.any? { |period| period.nil? || specific_teacher_periods([period]).empty? }
    return recorded.any? if required.empty?

    required.all? { |period| recorded.any? { |recorded_period| recorded_period.to_i == period } }
  end

  def weekday_names_to_numbers(weekdays)
    Array(weekdays).map do |weekday|
      case weekday.to_s
      when 'sunday' then 0
      when 'monday' then 1
      when 'tuesday' then 2
      when 'wednesday' then 3
      when 'thursday' then 4
      when 'friday' then 5
      when 'saturday' then 6
      end
    end.compact
  end

  def teacher_discipline_classrooms
    relation = TeacherDisciplineClassroom
      .includes(:teacher, discipline: :knowledge_area, classroom: :unity)
      .joins(:classroom)
    
    # Filtrar por ano - converter para string se necessário, pois o campo year pode ser string
    if @school_year.present?
      year_value = @school_year.to_s
      relation = relation.where(year: year_value)
    end

    relation = relation.where(classrooms: { unity_id: @unity_id }) if @unity_id.present?
    relation = relation.by_classroom(@classroom_id) if @classroom_id.present?
    relation = relation.by_teacher_id(@teacher_id) if @teacher_id.present?
    relation = relation.by_discipline_id(@discipline_id) if @discipline_id.present?

    relation
  end

  # Agrupadores (grouper), descritores/fichas conceituais e disciplinas de áreas com
  # group_descriptors não entram em datas pendentes — o lançamento é pela área de conhecimento.
  def excluded_discipline_for_pending_records?(discipline)
    self.class.discipline_excluded_from_pending_records?(discipline)
  end

  def filter_excluded_discipline_results!(results)
    results.reject! do |result|
      self.class.exclude_pending_record_row?(
        discipline_name: result[:discipline_name],
        knowledge_area_id: result[:knowledge_area_id],
        discipline_id: result[:discipline_id]
      )
    end
  end

  def calculate_weekly_hours(classroom_id, discipline_id, period)
    # Contar aulas semanais da disciplina no quadro de horários
    # Cada registro representa uma aula em um dia da semana
    count = LessonsBoardLessonWeekday
      .joins(teacher_discipline_classroom: [:discipline, :classroom])
      .joins(lessons_board_lesson: [:lessons_board])
      .where(classrooms: { id: classroom_id })
      .where(disciplines: { id: discipline_id })
      .where(lessons_boards: { period: period })
      .where(teacher_discipline_classrooms: { active: true })
      .where(teacher_discipline_classrooms: { discarded_at: nil })
      .count
    
    # Se não encontrar no quadro de horários, retorna 0
    count > 0 ? count : 0
  end

  def calculate_weeks_in_period(start_date, end_date, school_days)
    # Calcular número de semanas baseado nos dias letivos
    # Aproximação: dividir dias letivos por 5 (dias úteis da semana)
    return 0 if school_days.empty?
    
    weeks = (school_days.count.to_f / 5.0).ceil
    [weeks, 1].max # Mínimo de 1 semana
  end

  def get_all_disciplines_weekdays(classroom_id, discipline_ids, periods, teacher_id = nil)
    # Buscar todos os weekdays de uma vez para todas as disciplinas
    # Retorna dois hashes: [active_weekdays, discarded_weekdays]
    # active_weekdays: { discipline_id => [weekdays] } - quadros ativos
    # discarded_weekdays: { discipline_id => [weekdays] } - quadros excluídos
    # IMPORTANTE: Não filtra por teacher_id nos weekdays para garantir que se dois professores
    # têm a mesma disciplina, ambos vejam os mesmos dias pendentes, independente de qual
    # professor está associado ao weekday no quadro de aulas
    # O parâmetro teacher_id é mantido para compatibilidade, mas não é usado aqui
    
    active_result = {}
    discarded_result = {}
    
    # Buscar weekdays de quadros ativos (discarded_at IS NULL)
    # Não filtrar por teacher_id - buscar weekdays de todos os professores que têm a disciplina
    query_active = LessonsBoardLessonWeekday
      .joins(lessons_board_lesson: [lessons_board: [classrooms_grade: :classroom]])
      .joins(:teacher_discipline_classroom)
      .joins('INNER JOIN disciplines d ON d.id = teacher_discipline_classrooms.discipline_id')
      .where(classrooms: { id: classroom_id })
      .where('d.id IN (?)', discipline_ids)
      .where(teacher_discipline_classrooms: { active: true })
      .where(teacher_discipline_classrooms: { discarded_at: nil })
      .where('lessons_boards.discarded_at IS NULL')
      .where.not(weekday: nil)
      .where.not(teacher_discipline_classroom_id: nil)
    
    # IMPORTANTE: Filtrar por ano do quadro de aulas para garantir que está buscando do ano correto
    if @school_year.present?
      query_active = query_active.where(classrooms: { year: @school_year })
    end
    
    # Filtrar por período apenas se períodos foram fornecidos e não estão vazios
    if periods.present? && periods.any? { |p| p.present? }
      query_active = query_active.where(lessons_boards: { period: periods })
    end
    
    weekdays_data_active = query_active.distinct.pluck('d.id', :weekday)
    
    weekdays_data_active.each do |discipline_id, weekday|
      active_result[discipline_id] ||= []
      active_result[discipline_id] << weekday unless active_result[discipline_id].include?(weekday)
    end
    
    # Buscar weekdays de quadros excluídos (discarded_at IS NOT NULL)
    # Usar unscoped para ignorar default_scope e joins diretos nas tabelas
    # Verificar primeiro se há quadros excluídos no banco
    archived_since = effective_archived_since(classroom_id)
    sql_check = <<-SQL
      SELECT COUNT(*) 
      FROM lessons_boards lb
      INNER JOIN classrooms_grades cg ON cg.id = lb.classrooms_grade_id
      WHERE cg.classroom_id = #{classroom_id}
      AND lb.discarded_at IS NOT NULL
      #{archived_since ? "AND lb.discarded_at >= '#{archived_since}'" : ''}
    SQL
    discarded_boards_count = ActiveRecord::Base.connection.exec_query(sql_check).first&.dig('count') || 0
    
    # Usar unscoped para ignorar default_scope do LessonsBoardLessonWeekday
    # Não filtrar por teacher_id - buscar weekdays de todos os professores que têm a disciplina
    query_discarded = LessonsBoardLessonWeekday.unscoped
      .joins('INNER JOIN lessons_board_lessons lbl ON lbl.id = lessons_board_lesson_weekdays.lessons_board_lesson_id')
      .joins('INNER JOIN lessons_boards lb ON lb.id = lbl.lessons_board_id AND lb.discarded_at IS NOT NULL')
      .joins('INNER JOIN classrooms_grades cg ON cg.id = lb.classrooms_grade_id')
      .joins('INNER JOIN classrooms ON classrooms.id = cg.classroom_id')
      .joins('INNER JOIN teacher_discipline_classrooms tdc ON tdc.id = lessons_board_lesson_weekdays.teacher_discipline_classroom_id')
      .joins('INNER JOIN disciplines d ON d.id = tdc.discipline_id')
      .where(classrooms: { id: classroom_id })
      .where('d.id IN (?)', discipline_ids)
      .where(tdc: { active: true })
      .where(tdc: { discarded_at: nil })
      .where.not(weekday: nil)
      .where.not(teacher_discipline_classroom_id: nil)
    query_discarded = filter_effective_archived_boards(query_discarded, archived_since)
    
    # IMPORTANTE: Filtrar por ano do quadro de aulas para garantir que está buscando do ano correto
    if @school_year.present?
      query_discarded = query_discarded.where(classrooms: { year: @school_year })
    end
    
    # Filtrar por período se fornecido
    if periods.present? && periods.any? { |p| p.present? }
      query_discarded = query_discarded.where('lb.period IN (?)', periods.compact)
    end
    
    weekdays_data_discarded = query_discarded
      .distinct
      .pluck('d.id', :weekday)
    
    weekdays_data_discarded.each do |discipline_id, weekday|
      discarded_result[discipline_id] ||= []
      discarded_result[discipline_id] << weekday unless discarded_result[discipline_id].include?(weekday)
    end
    
    # Para disciplinas que não foram encontradas OU que foram encontradas mas sem weekdays, tenta sem filtrar por período
    missing_discipline_ids = discipline_ids.select { |id| active_result[id].blank? }
    if missing_discipline_ids.any?
      # Não filtrar por teacher_id - buscar weekdays de todos os professores que têm a disciplina
      weekdays_data_fallback = LessonsBoardLessonWeekday
        .joins(lessons_board_lesson: [lessons_board: [classrooms_grade: :classroom]])
        .joins(:teacher_discipline_classroom)
        .joins('INNER JOIN disciplines d ON d.id = teacher_discipline_classrooms.discipline_id')
        .where(classrooms: { id: classroom_id })
        .where('d.id IN (?)', missing_discipline_ids)
        .where(teacher_discipline_classrooms: { active: true })
        .where(teacher_discipline_classrooms: { discarded_at: nil })
        .where('lessons_boards.discarded_at IS NULL')
        .where.not(weekday: nil)
        .where.not(teacher_discipline_classroom_id: nil)
      
      # IMPORTANTE: Filtrar por ano do quadro de aulas para garantir que está buscando do ano correto
      if @school_year.present?
        weekdays_data_fallback = weekdays_data_fallback.where(classrooms: { year: @school_year })
      end
      
      weekdays_data_fallback = weekdays_data_fallback.distinct.pluck('d.id', :weekday)
      
      weekdays_data_fallback.each do |discipline_id, weekday|
        active_result[discipline_id] ||= []
        active_result[discipline_id] << weekday unless active_result[discipline_id].include?(weekday)
      end
      
      # Buscar também quadros excluídos sem período (fallback)
      # Não filtrar por teacher_id - buscar weekdays de todos os professores que têm a disciplina
      weekdays_data_discarded_fallback = LessonsBoardLessonWeekday.unscoped
        .joins('INNER JOIN lessons_board_lessons lbl ON lbl.id = lessons_board_lesson_weekdays.lessons_board_lesson_id')
        .joins('INNER JOIN lessons_boards lb ON lb.id = lbl.lessons_board_id AND lb.discarded_at IS NOT NULL')
        .joins('INNER JOIN classrooms_grades cg ON cg.id = lb.classrooms_grade_id')
        .joins('INNER JOIN classrooms ON classrooms.id = cg.classroom_id')
        .joins('INNER JOIN teacher_discipline_classrooms tdc ON tdc.id = lessons_board_lesson_weekdays.teacher_discipline_classroom_id')
        .joins('INNER JOIN disciplines d ON d.id = tdc.discipline_id')
        .where(classrooms: { id: classroom_id })
        .where('d.id IN (?)', missing_discipline_ids)
        .where(tdc: { active: true })
        .where(tdc: { discarded_at: nil })
        .where.not(weekday: nil)
        .where.not(teacher_discipline_classroom_id: nil)
      weekdays_data_discarded_fallback = filter_effective_archived_boards(weekdays_data_discarded_fallback, archived_since)
      
      # IMPORTANTE: Filtrar por ano do quadro de aulas para garantir que está buscando do ano correto
      if @school_year.present?
        weekdays_data_discarded_fallback = weekdays_data_discarded_fallback.where(classrooms: { year: @school_year })
      end
      
      weekdays_data_discarded_fallback = weekdays_data_discarded_fallback.distinct.pluck('d.id', :weekday)
            
      weekdays_data_discarded_fallback.each do |discipline_id, weekday|
        discarded_result[discipline_id] ||= []
        discarded_result[discipline_id] << weekday unless discarded_result[discipline_id].include?(weekday)
      end
    end
    
    # Buscar também quadros excluídos para todas as disciplinas, mesmo que tenham sido encontradas no ativo
    # Isso garante que encontramos todos os quadros excluídos, independente do período
    # Não filtrar por teacher_id - buscar weekdays de todos os professores que têm a disciplina
    weekdays_data_discarded_all = LessonsBoardLessonWeekday.unscoped
      .joins('INNER JOIN lessons_board_lessons lbl ON lbl.id = lessons_board_lesson_weekdays.lessons_board_lesson_id')
      .joins('INNER JOIN lessons_boards lb ON lb.id = lbl.lessons_board_id AND lb.discarded_at IS NOT NULL')
      .joins('INNER JOIN classrooms_grades cg ON cg.id = lb.classrooms_grade_id')
      .joins('INNER JOIN classrooms ON classrooms.id = cg.classroom_id')
      .joins('INNER JOIN teacher_discipline_classrooms tdc ON tdc.id = lessons_board_lesson_weekdays.teacher_discipline_classroom_id')
      .joins('INNER JOIN disciplines d ON d.id = tdc.discipline_id')
      .where(classrooms: { id: classroom_id })
      .where('d.id IN (?)', discipline_ids)
      .where(tdc: { active: true })
      .where(tdc: { discarded_at: nil })
      .where.not(weekday: nil)
      .where.not(teacher_discipline_classroom_id: nil)
    weekdays_data_discarded_all = filter_effective_archived_boards(weekdays_data_discarded_all, archived_since)
    
    # IMPORTANTE: Filtrar por ano do quadro de aulas para garantir que está buscando do ano correto
    if @school_year.present?
      weekdays_data_discarded_all = weekdays_data_discarded_all.where(classrooms: { year: @school_year })
    end
    
    weekdays_data_discarded_all = weekdays_data_discarded_all.distinct.pluck('d.id', :weekday)
        
    weekdays_data_discarded_all.each do |discipline_id, weekday|
      discarded_result[discipline_id] ||= []
      discarded_result[discipline_id] << weekday unless discarded_result[discipline_id].include?(weekday)
    end
        
    [active_result, discarded_result]
  end

  def get_discipline_weekdays(classroom_id, discipline_id, period)
    # Método mantido para compatibilidade, mas agora usa o método otimizado
    all_weekdays, _discarded_weekdays = get_all_disciplines_weekdays(classroom_id, [discipline_id], [period])
    all_weekdays[discipline_id] || []
  end

  def get_knowledge_areas_weekdays(classroom_id, knowledge_area_ids, periods, teacher_id = nil)
    # Buscar weekdays para áreas de conhecimento através das disciplinas que pertencem a essas áreas
    # Retorna dois hashes: [active_weekdays, discarded_weekdays]
    # active_weekdays: { knowledge_area_id => [weekdays] } - quadros ativos
    # discarded_weekdays: { knowledge_area_id => [weekdays] } - quadros excluídos
    # Se teacher_id for fornecido, filtra apenas as disciplinas desse professor na turma
    # IMPORTANTE: Os weekdays não são filtrados por teacher_id para garantir que se dois professores
    # têm a mesma disciplina, ambos vejam os mesmos dias pendentes
    
    active_result = {}
    discarded_result = {}
    return [active_result, discarded_result] if knowledge_area_ids.blank?
    
    # Buscar disciplinas que pertencem às áreas de conhecimento
    # Se teacher_id for fornecido, filtrar apenas disciplinas desse professor na turma
    if teacher_id.present?
      # Buscar disciplinas do professor através de teacher_discipline_classroom
      discipline_ids = TeacherDisciplineClassroom
        .where(classroom_id: classroom_id)
        .where(teacher_id: teacher_id)
        .where(active: true)
        .where(discarded_at: nil)
        .joins(:discipline)
        .where(disciplines: { knowledge_area_id: knowledge_area_ids })
        .pluck(:discipline_id)
        .uniq
    else
      # Se não houver teacher_id, buscar todas as disciplinas das áreas de conhecimento
      discipline_ids = Discipline.where(knowledge_area_id: knowledge_area_ids)
                                 .pluck(:id)
    end
    
    return [active_result, discarded_result] if discipline_ids.blank?
    
    # Buscar weekdays das disciplinas (ativos e excluídos)
    # Passar teacher_id para filtrar apenas os weekdays do professor específico
    all_weekdays, discarded_weekdays = get_all_disciplines_weekdays(classroom_id, discipline_ids, periods || [], teacher_id)
    
    # Agrupar weekdays por área de conhecimento
    knowledge_area_ids.each do |knowledge_area_id|
      # Buscar disciplinas desta área de conhecimento
      # Discipline tem belongs_to :knowledge_area, então buscar diretamente por knowledge_area_id
      ka_discipline_ids = Discipline.where(knowledge_area_id: knowledge_area_id)
                                    .pluck(:id)
      
      # Coletar todos os weekdays das disciplinas desta área (ativos e excluídos)
      active_weekdays = []
      discarded_weekdays_ka = []
      ka_discipline_ids.each do |discipline_id|
        active_weekdays.concat(all_weekdays[discipline_id] || [])
        discarded_weekdays_ka.concat(discarded_weekdays[discipline_id] || [])
      end
      
      active_result[knowledge_area_id] = active_weekdays.uniq
      discarded_result[knowledge_area_id] = discarded_weekdays_ka.uniq
    end
    
    [active_result, discarded_result]
  end

  def get_teacher_weekdays(classroom_id, teacher_ids, periods)
    # Buscar todos os weekdays de todos os professores na turma
    # Retorna um array único de weekdays: ['monday', 'tuesday', etc]
    # Sem período, usa o quadro inteiro da turma.

    result = []
    periods = Array(periods).select(&:present?)

    weekdays_query = LessonsBoardLessonWeekday
      .joins(lessons_board_lesson: [lessons_board: [classrooms_grade: :classroom]])
      .joins(:teacher_discipline_classroom)
      .where(classrooms: { id: classroom_id })
      .where(teacher_discipline_classrooms: { teacher_id: teacher_ids })
      .where(teacher_discipline_classrooms: { active: true })
      .where(teacher_discipline_classrooms: { discarded_at: nil })
      .where.not(weekday: nil)
      .where.not(teacher_discipline_classroom_id: nil)
    weekdays_query = weekdays_query.where(lessons_boards: { period: periods }) if periods.any?

    # IMPORTANTE: Filtrar por ano do quadro de aulas para garantir que está buscando do ano correto
    if @school_year.present?
      weekdays_query = weekdays_query.where(classrooms: { year: @school_year })
    end

    weekdays_data = weekdays_query.distinct.pluck(:weekday)
    result.concat(weekdays_data)

    # Se o filtro de período não achou nada, tenta o quadro inteiro da turma
    if result.empty? && periods.any?
      weekdays_query_fallback = LessonsBoardLessonWeekday
        .joins(lessons_board_lesson: [lessons_board: [classrooms_grade: :classroom]])
        .joins(:teacher_discipline_classroom)
        .where(classrooms: { id: classroom_id })
        .where(teacher_discipline_classrooms: { teacher_id: teacher_ids })
        .where(teacher_discipline_classrooms: { active: true })
        .where(teacher_discipline_classrooms: { discarded_at: nil })
        .where.not(weekday: nil)
        .where.not(teacher_discipline_classroom_id: nil)
      
      # IMPORTANTE: Filtrar por ano do quadro de aulas para garantir que está buscando do ano correto
      if @school_year.present?
        weekdays_query_fallback = weekdays_query_fallback.where(classrooms: { year: @school_year })
      end
      
      weekdays_data_fallback = weekdays_query_fallback.distinct.pluck(:weekday)
      result.concat(weekdays_data_fallback)
    end
    
    result.uniq
  end

  def get_week_number(date)
    # Retorna um identificador único para a semana da data (ISO 8601: segunda-feira como início)
    # Formato: [ano, número_da_semana]
    date = date.to_date
    
    # cweek retorna o número da semana ISO 8601 (segunda-feira como início)
    # cwyear retorna o ano da semana ISO 8601
    week_number = [date.cwyear, date.cweek]
    
    week_number
  end

  # discarded_at do último quadro arquivado da turma (data de troca do quadro).
  # Ignora quadros "excluídos" (discarded_at anterior ao início do calendário).
  def lessons_board_archive_date(classroom_id)
    @lessons_board_archive_dates ||= {}
    return @lessons_board_archive_dates[classroom_id] if @lessons_board_archive_dates.key?(classroom_id)

    query = LessonsBoard.unscoped
      .joins(classrooms_grade: :classroom)
      .where(classrooms_grades: { classroom_id: classroom_id })
      .where.not(discarded_at: nil)

    query = query.where(classrooms: { year: @school_year }) if @school_year.present?

    archived_since = effective_archived_since(classroom_id)
    query = query.where('lessons_boards.discarded_at >= ?', archived_since) if archived_since

    @lessons_board_archive_dates[classroom_id] = discarded_at_as_local_date(query.maximum(:discarded_at))
  end

  # discarded_at é gravado com end_of_day (23:59 em Brasília = madrugada do dia seguinte em UTC).
  # maximum() devolve o timestamp em UTC; to_date sem fuso adianta um dia e mistura
  # o weekday do quadro arquivado na vigência do quadro atual.
  def discarded_at_as_local_date(discarded_at)
    return if discarded_at.blank?

    discarded_at.in_time_zone.to_date
  end

  def effective_archived_since(classroom_id)
    @effective_archived_since ||= {}
    return @effective_archived_since[classroom_id] if @effective_archived_since.key?(classroom_id)

    classroom = Classroom.find_by(id: classroom_id)
    unless classroom
      @effective_archived_since[classroom_id] = nil
      return nil
    end

    year = @school_year.presence || classroom.year
    calendar = CurrentSchoolCalendarFetcher.new(classroom.unity, classroom, year).fetch
    @effective_archived_since[classroom_id] = calendar&.first_day&.to_date&.beginning_of_day
  rescue StandardError
    @effective_archived_since[classroom_id] = nil
  end

  def filter_effective_archived_boards(relation, archived_since)
    return relation if archived_since.blank?

    relation.where('lb.discarded_at >= ?', archived_since)
  end

  # Regra: date <= archive_date (até quando funcionou) => arquivado; date > archive_date => ativo.
  def school_days_by_board_archive_date(all_school_days, active_weekdays, archived_weekdays, archive_date)
    all_school_days.select do |date|
      wd = get_equivalent_weekday_number(date)
      numbers = if archive_date && date <= archive_date
                  archived_weekdays.presence || active_weekdays
                else
                  active_weekdays.presence || archived_weekdays
                end
      numbers.include?(wd)
    end
  end

  def has_record_in_same_week_from_discarded_board?(pending_date, loaded_discarded_dates, school_days_discarded, classroom, discipline, is_general_frequency, today, discarded_weekday_numbers)
    # Verifica se há registro na mesma semana que esteja em um dia de quadro excluído
    # IMPORTANTE: Só retorna true se realmente houver um registro em um quadro excluído na mesma semana
    # e esse registro esteja compensando especificamente essa pendência
    # GARANTE que está verificando na mesma turma e disciplina
    return false if discarded_weekday_numbers.blank?
    
    pending_week = get_week_number(pending_date)
    
    # Primeiro verificar nos registros já carregados (que já foram identificados como estando em quadros excluídos)
    # Esses registros já foram filtrados por turma e disciplina antes de serem passados aqui
    has_discarded_in_same_week = loaded_discarded_dates.any? do |discarded_date|
      discarded_week = get_week_number(discarded_date)
      discarded_week == pending_week
    end
    
    # Se não encontrou nos registros já carregados, verificar diretamente no banco
    # Mas apenas se realmente houver weekdays descartados para verificar
    # IMPORTANTE: Sempre filtrar por turma e disciplina para garantir que está verificando o registro correto
    if !has_discarded_in_same_week && discarded_weekday_numbers.any?
      week_start = pending_date.beginning_of_week(:monday)
      week_end = pending_date.end_of_week(:monday)
      
      # Buscar registros na mesma semana que estejam em dias de quadro excluído
      # GARANTIR que está filtrando por turma e disciplina corretamente
      week_records = if is_general_frequency
        DailyFrequency
          .by_classroom_id(classroom.id)  # Filtrar por turma
          .general_frequency  # Frequência geral (sem disciplina específica)
          .where('frequency_date >= ? AND frequency_date <= ?', week_start, week_end)
          .where('frequency_date <= ?', today)
          .pluck(:frequency_date)
          .map(&:to_date)
      else
        DailyFrequency
          .by_classroom_id(classroom.id)  # Filtrar por turma
          .where(discipline_id: discipline.id)  # Filtrar por disciplina
          .where('frequency_date >= ? AND frequency_date <= ?', week_start, week_end)
          .where('frequency_date <= ?', today)
          .pluck(:frequency_date)
          .map(&:to_date)
      end
      
      # Verificar se algum registro da semana está em um dia de quadro excluído
      # E está na mesma semana da pendência
      # Os registros já foram filtrados por turma e disciplina acima
      has_discarded_in_same_week = week_records.any? do |record_date|
        record_week = get_week_number(record_date)
        # Verificar se o dia da semana do registro está nos weekdays descartados
        # IMPORTANTE: Para sábados mapeados, usar o dia equivalente ao invés do próprio sábado
        is_in_discarded = discarded_weekday_numbers.include?(get_equivalent_weekday_number(record_date))
        record_week == pending_week && is_in_discarded
      end
    end
    
    has_discarded_in_same_week
  end

  def has_content_record_in_same_week_from_discarded_board?(pending_date, loaded_discarded_dates, school_days_discarded, classroom, discipline, today, discarded_weekday_numbers)
    # Verifica se há registro de conteúdo na mesma semana que esteja em um dia de quadro excluído
    # Primeiro verifica nos registros já carregados, depois busca diretamente no banco se necessário
    # GARANTE que está verificando na mesma turma e disciplina
    return false if discarded_weekday_numbers.blank?
    
    pending_week = get_week_number(pending_date)
    
    # Primeiro verificar nos registros já carregados (que já foram identificados como estando em quadros excluídos)
    # Esses registros já foram filtrados por turma e disciplina antes de serem passados aqui
    has_discarded_in_same_week = loaded_discarded_dates.any? do |discarded_date|
      discarded_week = get_week_number(discarded_date)
      discarded_week == pending_week
    end
    
    # Se não encontrou, verificar diretamente no banco se existe registro na mesma semana
    # IMPORTANTE: Sempre filtrar por turma e disciplina para garantir que está verificando o registro correto
    if !has_discarded_in_same_week && discarded_weekday_numbers.any?
      week_start = pending_date.beginning_of_week(:monday)
      week_end = pending_date.end_of_week(:monday)
      
      # Buscar registros de conteúdo na mesma semana
      # GARANTIR que está filtrando por turma e disciplina corretamente
      week_records = DisciplineContentRecord
        .joins(:content_record)
        .where(content_records: { classroom_id: classroom.id })  # Filtrar por turma
        .where(discipline_id: discipline.id)  # Filtrar por disciplina
        .where('content_records.record_date >= ? AND content_records.record_date <= ?', week_start, week_end)
        .where('content_records.record_date <= ?', today)
        .pluck('content_records.record_date')
        .map(&:to_date)
      
      # Verificar se algum registro da semana está em um dia de quadro excluído
      # Verificar diretamente pelo dia da semana (wday) ao invés de verificar se está em school_days_discarded
      # porque school_days_discarded só inclui dias letivos no range, e o registro pode estar fora
      has_discarded_in_same_week = week_records.any? do |record_date|
        record_week = get_week_number(record_date)
        # Verificar se o dia da semana do registro está nos weekdays descartados
        # IMPORTANTE: Para sábados mapeados, usar o dia equivalente ao invés do próprio sábado
        is_in_discarded = discarded_weekday_numbers.include?(get_equivalent_weekday_number(record_date))
        if record_week == pending_week && is_in_discarded
          true
        else
          false
        end
      end
    end
    
    has_discarded_in_same_week
  end

  def has_knowledge_area_content_record_in_same_week_from_discarded_board?(pending_date, loaded_discarded_dates, school_days_discarded, classroom, knowledge_area_id, today, discarded_weekday_numbers, teacher_ids: nil)
    # Verifica se há registro de conteúdo de área de conhecimento na mesma semana que esteja em um dia de quadro excluído
    # Primeiro verifica nos registros já carregados, depois busca diretamente no banco se necessário
    # GARANTE que está verificando na mesma turma e área de conhecimento
    return false if discarded_weekday_numbers.blank?
    
    pending_week = get_week_number(pending_date)
    
    # Primeiro verificar nos registros já carregados (que já foram identificados como estando em quadros excluídos)
    # Esses registros já foram filtrados por turma e área de conhecimento antes de serem passados aqui
    has_discarded_in_same_week = loaded_discarded_dates.any? do |discarded_date|
      discarded_week = get_week_number(discarded_date)
      discarded_week == pending_week
    end
    
    # Se não encontrou, verificar diretamente no banco se existe registro na mesma semana
    # IMPORTANTE: Sempre filtrar por turma e área de conhecimento para garantir que está verificando o registro correto
    if !has_discarded_in_same_week && discarded_weekday_numbers.any?
      week_start = pending_date.beginning_of_week(:monday)
      week_end = pending_date.end_of_week(:monday)
      
      # Buscar registros de conteúdo de área de conhecimento na mesma semana
      # GARANTIR que está filtrando por turma e área de conhecimento corretamente
      week_records = KnowledgeAreaContentRecord
        .joins(:content_record)
        .joins(:knowledge_areas)
        .where(content_records: { classroom_id: classroom.id })  # Filtrar por turma
        .where(knowledge_areas: { id: knowledge_area_id })  # Filtrar por área de conhecimento
        .where('content_records.record_date >= ? AND content_records.record_date <= ?', week_start, week_end)
        .where('content_records.record_date <= ?', today)
      week_records = week_records.where(content_records: { teacher_id: teacher_ids }) if teacher_ids.present?
      week_records = week_records.pluck('content_records.record_date').map(&:to_date)
      
      # Verificar se algum registro da semana está em um dia de quadro excluído
      # Verificar diretamente pelo dia da semana (wday) ao invés de verificar se está em school_days_discarded
      # porque school_days_discarded só inclui dias letivos no range, e o registro pode estar fora
      has_discarded_in_same_week = week_records.any? do |record_date|
        record_week = get_week_number(record_date)
        # Verificar se o dia da semana do registro está nos weekdays descartados
        # IMPORTANTE: Para sábados mapeados, usar o dia equivalente ao invés do próprio sábado
        is_in_discarded = discarded_weekday_numbers.include?(get_equivalent_weekday_number(record_date))
        if record_week == pending_week && is_in_discarded
          true
        else
          false
        end
      end
    end
    
    has_discarded_in_same_week
  end

  def content_dates_and_makeups(rows)
    dates = []
    makeups = Set.new
    Array(rows).each do |record_date, entry_type|
      date = record_date.to_date
      dates << date
      makeups << date if entry_type.to_s == ContentRecordEntryTypes::MAKEUP
    end
    [dates, makeups]
  end

  def reject_regular_content_already_recorded(pending_content_dates, content_groups, started_as_discipline,
                                              classroom, discipline_ids, today, teacher_ids)
    return pending_content_dates unless started_as_discipline

    group_dates = Array(content_groups).flat_map { |group| Array(group[:dates]) }.map(&:to_date).to_set
    pending_content_dates.reject do |date|
      next false if group_dates.include?(date.to_date)

      has_discipline_content_record_on_date?(
        classroom, discipline_ids, date, today, teacher_ids: teacher_ids
      )
    end
  end

  def has_discipline_content_record_on_date?(classroom, discipline_ids, date, today, teacher_ids: nil)
    # Verifica se há registro de conteúdo por disciplina na data especificada
    # Para turmas infantis onde o professor iniciou preenchimento por disciplina
    return false if date > today
    return false if discipline_ids.blank?
    
    relation = DisciplineContentRecord
      .joins(:content_record)
      .where(content_records: { classroom_id: classroom.id })
      .where(discipline_id: discipline_ids)
      .where('content_records.record_date = ?', date)
    relation = relation.where(content_records: { teacher_id: teacher_ids }) if teacher_ids.present?
    relation.where(
      'content_records.entry_type IS NULL OR content_records.entry_type <> ?',
      ContentRecordEntryTypes::MAKEUP
    ).exists?
  end

  INFANTIL_GRADE_PATTERN = /creche|pre|pre i|pre ii|pre[- ]escola(r)?|maternal|bercario|jardim|infantil|aee/
  INFANTIL_COURSE_PATTERN = /infantil|aee/

  def is_infantil_classroom?(classroom)
    classroom.classrooms_grades.any? do |classroom_grade|
      infantil_grade?(classroom_grade.grade)
    end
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

  def infantil_knowledge_area_ids_for_classroom(classroom, teacher_id)
    infantil_discipline_ids = discipline_ids_for_grade_ids(classroom, infantil_grade_ids(classroom), teacher_id)
    return [] if infantil_discipline_ids.blank?

    KnowledgeArea.joins(:disciplines)
                 .where(disciplines: { id: infantil_discipline_ids })
                 .distinct
                 .pluck(:id)
  end

  def infantil_knowledge_area_param?(classroom, teacher_id, param_id)
    return false if param_id.blank? || classroom.blank? || teacher_id.blank?

    infantil_knowledge_area_ids_for_classroom(classroom, teacher_id).map(&:to_s).include?(param_id.to_s)
  end

  def discipline_ids_for_grade_ids(classroom, grade_ids, teacher_id)
    return [] if classroom.blank? || grade_ids.blank? || teacher_id.blank?

    TeacherDisciplineClassroom
      .by_teacher_id(teacher_id)
      .by_classroom(classroom)
      .by_year(@school_year)
      .where(grade_id: grade_ids)
      .pluck(:discipline_id)
      .uniq
  end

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

  def add_saturdays_from_lesson_boards(all_school_days, start_date, end_date, classroom_id)
    sabados_letivos_map = saturdays_mapping.mapping

    return all_school_days if sabados_letivos_map.blank?
    
    # Buscar todos os sábados no intervalo de datas
    saturdays_in_range = start_date.upto(end_date).select { |date| date.saturday? }
    
    # Para cada sábado, verificar se está mapeado e se o dia equivalente está no quadro de aulas
    saturdays_to_add = []
    saturdays_in_range.each do |saturday_date|
      # Verificar se o sábado está mapeado no arquivo de configuração
      date_key = saturday_date.strftime("%Y-%m-%d")
      equivalent_weekday = sabados_letivos_map[date_key]
      
      next if equivalent_weekday.blank?
      
      # Verificar se o dia equivalente está no quadro de aulas para esta turma
      has_equivalent_weekday = LessonsBoardLessonWeekday
        .joins(lessons_board_lesson: [lessons_board: [classrooms_grade: :classroom]])
        .joins(:teacher_discipline_classroom)
        .where(classrooms: { id: classroom_id })
        .where(teacher_discipline_classrooms: { active: true })
        .where(teacher_discipline_classrooms: { discarded_at: nil })
        .where('lessons_boards.discarded_at IS NULL')
        .where(weekday: equivalent_weekday)
      
      # IMPORTANTE: Filtrar por ano do quadro de aulas para garantir que está buscando do ano correto
      if @school_year.present?
        has_equivalent_weekday = has_equivalent_weekday.where(classrooms: { year: @school_year })
      end
      
      # Se o dia equivalente estiver no quadro de aulas, adicionar o sábado
      if has_equivalent_weekday.exists?
        saturdays_to_add << saturday_date unless all_school_days.include?(saturday_date)
      end
    end
    
    # Retornar a lista atualizada com os sábados adicionados
    (all_school_days + saturdays_to_add).sort
  end

  def saturdays_mapping
    @saturdays_mapping ||= SchoolSaturdaysMapping.new(school_calendar: @current_school_calendar)
  end

  def get_equivalent_weekday_number(date)
    saturdays_mapping.weekday_number_for(date)
  end

  def filter_saturdays_by_events(pending_dates, classroom, school_calendar)
    # Filtra sábados pendentes baseado em eventos cadastrados
    # Se um sábado não tiver evento cadastrado ou o evento não se aplicar à turma, remove da lista
    return pending_dates if pending_dates.blank? || school_calendar.blank?
    
    # Obter IDs dos cursos da turma
    classroom_course_ids = classroom.courses.map(&:id)
    
    pending_dates.reject do |date|
      # Só processar sábados
      next false unless date.saturday?
      
      # Buscar eventos cadastrados para esta data
      events = school_calendar.events.by_date(date)
      
      # Se não houver eventos, remover o sábado da lista de pendentes
      next true if events.blank?
      
      # Verificar se algum evento se aplica à turma
      has_applicable_event = events.any? do |event|
        # Se o evento for geral (by_unity), verificar se a turma é da mesma unidade
        if event.coverage_by_unity?
          event.unity_id == classroom.unity_id
        # Se o evento for por curso e a turma for do mesmo curso, aplicar
        elsif event.coverage_by_course? && event.course_id.present?
          classroom_course_ids.include?(event.course_id)
        # Se o evento for por grade e a turma tiver o mesmo grade, aplicar
        elsif event.coverage_by_grade? && event.grade_id.present?
          classroom.grade_ids.include?(event.grade_id)
        # Se o evento for por turma e for a mesma turma, aplicar
        elsif event.coverage_by_classroom? && event.classroom_id.present?
          classroom.id == event.classroom_id
        else
          false
        end
      end
      
      # Se não houver evento aplicável, remover da lista
      !has_applicable_event
    end
  end

  # Turnos do professor na área (matutino, vespertino ou noturno).
  # Integral não entra: cada professora responde pelos próprios dias do quadro.
  def infantil_specific_periods(classroom, teacher_id, knowledge_area_ids)
    discipline_ids = TeacherDisciplineClassroom
      .where(classroom_id: classroom.id, teacher_id: teacher_id)
      .joins(:discipline)
      .where(disciplines: { knowledge_area_id: knowledge_area_ids })
      .pluck(:discipline_id)

    discipline_ids = [nil] if discipline_ids.empty?

    periods = discipline_ids.flat_map do |discipline_id|
      TeacherPeriodFetcher.new(teacher_id, classroom.id, discipline_id).teacher_periods
    end

    infantil_period_values(periods)
  end

  def infantil_period_values(periods)
    Array(periods).map(&:to_i).select { |period| period.positive? && period != Periods::FULL.to_i }.uniq
  end

  # Quem pode encerrar conteúdo e frequência da área: o próprio professor,
  # quem divide o mesmo turno e quem saiu do quadro (substituição), mesmo com vínculo ativo.
  # Colega que continua no quadro, em outro dia, não entra.
  def infantil_shift_teacher_ids(classroom, teacher_id, periods, knowledge_area_ids)
    ids = [teacher_id]
    year = @school_year.presence || classroom.year
    scope = TeacherDisciplineClassroom.unscoped.where(classroom_id: classroom.id)
    scope = scope.joins(:discipline).where(disciplines: { knowledge_area_id: knowledge_area_ids }) if knowledge_area_ids.present?
    scope = scope.where(year: [year, year.to_s]) if year.present?

    period_values = infantil_period_values(periods)
    if period_values.blank?
      replaced_ids = scope.where(period: [nil, 0, Periods::FULL.to_i])
                          .where('teacher_discipline_classrooms.active = ? OR teacher_discipline_classrooms.discarded_at IS NOT NULL', false)
                          .distinct
                          .pluck(:teacher_id)
      still_active_ids = TeacherDisciplineClassroom.where(classroom_id: classroom.id, teacher_id: replaced_ids)
                                                   .joins(:discipline)
                                                   .where(disciplines: { knowledge_area_id: knowledge_area_ids })
                                                   .distinct
                                                   .pluck(:teacher_id)
      ids.concat(replaced_ids - still_active_ids)
    else
      ids.concat(scope.where(period: period_values).distinct.pluck(:teacher_id))
      ids.concat(teacher_ids_from_shift_boards(classroom, period_values, knowledge_area_ids))
    end

    ids.concat(infantil_off_board_teacher_ids(classroom, knowledge_area_ids, periods))
    ids.compact.uniq
  end

  # Professora da área que não está mais no quadro. O lançamento dela vale para quem assumiu o dia.
  def infantil_off_board_teacher_ids(classroom, knowledge_area_ids, periods)
    year = @school_year.presence || classroom.year
    scope = TeacherDisciplineClassroom.unscoped.where(classroom_id: classroom.id)
    scope = scope.joins(:discipline).where(disciplines: { knowledge_area_id: knowledge_area_ids }) if knowledge_area_ids.present?
    scope = scope.where(year: [year, year.to_s]) if year.present?

    period_values = infantil_period_values(periods)
    if period_values.present?
      scope = scope.where(period: period_values + [nil, 0, Periods::FULL.to_i])
    end

    on_board = infantil_teacher_ids_on_active_board(classroom, knowledge_area_ids)
    scope.distinct.pluck(:teacher_id) - on_board
  end

  def infantil_teacher_ids_on_active_board(classroom, knowledge_area_ids)
    discipline_ids = Discipline.where(knowledge_area_id: knowledge_area_ids).pluck(:id)
    return [] if discipline_ids.blank?

    query = LessonsBoardLessonWeekday
      .joins(lessons_board_lesson: [lessons_board: [classrooms_grade: :classroom]])
      .joins(:teacher_discipline_classroom)
      .where(classrooms: { id: classroom.id })
      .where(teacher_discipline_classrooms: { discipline_id: discipline_ids, active: true, discarded_at: nil })
      .where('lessons_boards.discarded_at IS NULL')
      .where.not(teacher_discipline_classroom_id: nil)
    query = query.where(classrooms: { year: @school_year }) if @school_year.present?
    query.distinct.pluck('teacher_discipline_classrooms.teacher_id')
  end

  def teacher_ids_from_shift_boards(classroom, period_values, knowledge_area_ids = nil)
    query = LessonsBoardLessonWeekday.unscoped
      .joins('INNER JOIN lessons_board_lessons lbl ON lbl.id = lessons_board_lesson_weekdays.lessons_board_lesson_id')
      .joins('INNER JOIN lessons_boards lb ON lb.id = lbl.lessons_board_id')
      .joins('INNER JOIN classrooms_grades cg ON cg.id = lb.classrooms_grade_id')
      .joins('INNER JOIN teacher_discipline_classrooms tdc ON tdc.id = lessons_board_lesson_weekdays.teacher_discipline_classroom_id')
      .where('cg.classroom_id = ?', classroom.id)
      .where(lb: { period: period_values })
    if knowledge_area_ids.present?
      query = query.joins('INNER JOIN disciplines d ON d.id = tdc.discipline_id')
                   .where('d.knowledge_area_id IN (?)', knowledge_area_ids)
    end
    query.distinct.pluck('tdc.teacher_id')
  end

  def infantil_pending_record_scope(classroom, teacher_id, knowledge_area_ids)
    periods = infantil_specific_periods(classroom, teacher_id, knowledge_area_ids)
    {
      periods: periods,
      teacher_ids: infantil_shift_teacher_ids(classroom, teacher_id, periods, knowledge_area_ids)
    }
  end

  def infantil_frequency_scope(relation, teacher_ids, periods)
    period_values = infantil_period_values(periods)
    if period_values.present?
      relation.where(
        'daily_frequencies.period IN (?) OR ((daily_frequencies.period IS NULL OR daily_frequencies.period = ?) AND daily_frequencies.owner_teacher_id IN (?))',
        period_values,
        Periods::FULL.to_i,
        teacher_ids
      )
    else
      relation.where(owner_teacher_id: teacher_ids)
    end
  end

  def infantil_general_frequency_dates(classroom, start_date, end_date, today, teacher_ids, periods)
    infantil_general_frequency_split(classroom, start_date, end_date, today, teacher_ids, periods).first.to_a
  end

  def infantil_general_frequency_split(classroom, start_date, end_date, today, teacher_ids, periods)
    relation = DailyFrequency
      .by_classroom_id(classroom.id)
      .general_frequency
      .by_frequency_date_between(start_date, end_date)
      .where('frequency_date <= ?', today)

    rows = infantil_frequency_scope(relation, teacher_ids, periods).pluck(:frequency_date, :entry_type)
    regular_dates = Set.new
    makeup_dates = Set.new
    rows.each do |frequency_date, entry_type|
      day = frequency_date.to_date
      if frequency_entry_is_makeup?(entry_type)
        makeup_dates << day
      elsif frequency_entry_closes_neither?(entry_type)
        next
      else
        regular_dates << day
      end
    end
    [regular_dates, makeup_dates]
  end

  # Frequência geral por área: o nome no quadro do turno limita os dias.
  # Sem o nome nesse turno, valem os dias das disciplinas dela no quadro.
  def infantil_general_pending_weekdays(classroom_id, knowledge_area_ids, teacher_id, periods)
    named, named_discarded = infantil_knowledge_area_weekdays(
      classroom_id, knowledge_area_ids, [teacher_id], periods, allow_other_periods: false
    )
    return [named, named_discarded] if named.values.any?(&:present?)

    infantil_discipline_board_weekdays(classroom_id, knowledge_area_ids, teacher_id, periods)
  end

  def infantil_discipline_board_weekdays(classroom_id, knowledge_area_ids, teacher_id, periods)
    active_result = {}
    discarded_result = {}
    discipline_ids = TeacherDisciplineClassroom
      .where(classroom_id: classroom_id, teacher_id: teacher_id)
      .joins(:discipline)
      .where(disciplines: { knowledge_area_id: knowledge_area_ids })
      .pluck(:discipline_id)
      .uniq
    return [active_result, discarded_result] if discipline_ids.blank?

    period_values = infantil_period_values(periods)
    active_rows = infantil_board_weekdays(classroom_id, discipline_ids, nil, period_values, discarded: false)
    if active_rows.blank?
      active_rows = infantil_board_weekdays(classroom_id, discipline_ids, nil, [], discarded: false)
    end
    discarded_rows = infantil_board_weekdays(classroom_id, discipline_ids, nil, period_values, discarded: true)
    if discarded_rows.blank? && period_values.present?
      discarded_rows = infantil_board_weekdays(classroom_id, discipline_ids, nil, [], discarded: true)
    end

    knowledge_area_by_discipline = Discipline.where(id: discipline_ids).pluck(:id, :knowledge_area_id).to_h
    group_weekdays_by_knowledge_area(active_rows, knowledge_area_by_discipline, active_result)
    group_weekdays_by_knowledge_area(discarded_rows, knowledge_area_by_discipline, discarded_result)

    [active_result, discarded_result]
  end

  # Dias de aula da área deste professor. O colega de outro dia do quadro não entra.
  def infantil_knowledge_area_weekdays(classroom_id, knowledge_area_ids, teacher_ids, periods, allow_other_periods: true)
    active_result = {}
    discarded_result = {}
    return [active_result, discarded_result] if knowledge_area_ids.blank? || teacher_ids.blank?

    discipline_ids = TeacherDisciplineClassroom
      .where(classroom_id: classroom_id, teacher_id: teacher_ids)
      .joins(:discipline)
      .where(disciplines: { knowledge_area_id: knowledge_area_ids })
      .pluck(:discipline_id)
      .uniq
    return [active_result, discarded_result] if discipline_ids.blank?

    period_values = infantil_period_values(periods)
    active_rows = infantil_board_weekdays(classroom_id, discipline_ids, teacher_ids, period_values, discarded: false)
    if active_rows.blank? && period_values.present? && allow_other_periods
      active_rows = infantil_board_weekdays(classroom_id, discipline_ids, teacher_ids, [], discarded: false)
    end
    discarded_rows = infantil_board_weekdays(classroom_id, discipline_ids, teacher_ids, period_values, discarded: true)

    knowledge_area_by_discipline = Discipline.where(id: discipline_ids).pluck(:id, :knowledge_area_id).to_h
    group_weekdays_by_knowledge_area(active_rows, knowledge_area_by_discipline, active_result)
    group_weekdays_by_knowledge_area(discarded_rows, knowledge_area_by_discipline, discarded_result)

    [active_result, discarded_result]
  end

  def group_weekdays_by_knowledge_area(rows, knowledge_area_by_discipline, result)
    rows.each do |discipline_id, weekday|
      knowledge_area_id = knowledge_area_by_discipline[discipline_id]
      next if knowledge_area_id.blank?

      result[knowledge_area_id] ||= []
      result[knowledge_area_id] << weekday unless result[knowledge_area_id].include?(weekday)
    end
  end

  def infantil_board_weekdays(classroom_id, discipline_ids, teacher_ids, period_values, discarded:)
    if discarded
      archived_since = effective_archived_since(classroom_id)
      query = LessonsBoardLessonWeekday.unscoped
        .joins('INNER JOIN lessons_board_lessons lbl ON lbl.id = lessons_board_lesson_weekdays.lessons_board_lesson_id')
        .joins('INNER JOIN lessons_boards lb ON lb.id = lbl.lessons_board_id AND lb.discarded_at IS NOT NULL')
        .joins('INNER JOIN classrooms_grades cg ON cg.id = lb.classrooms_grade_id')
        .joins('INNER JOIN classrooms ON classrooms.id = cg.classroom_id')
        .joins('INNER JOIN teacher_discipline_classrooms tdc ON tdc.id = lessons_board_lesson_weekdays.teacher_discipline_classroom_id')
        .joins('INNER JOIN disciplines d ON d.id = tdc.discipline_id')
        .where(classrooms: { id: classroom_id })
        .where('d.id IN (?)', discipline_ids)
        .where(tdc: { active: true, discarded_at: nil })
        .where.not(weekday: nil)
        .where.not(teacher_discipline_classroom_id: nil)
      query = query.where(tdc: { teacher_id: teacher_ids }) if teacher_ids.present?
      query = filter_effective_archived_boards(query, archived_since)
      query = query.where(classrooms: { year: @school_year }) if @school_year.present?
      query = query.where(lb: { period: period_values }) if period_values.present?
      query.distinct.pluck('d.id', :weekday)
    else
      query = LessonsBoardLessonWeekday
        .joins(lessons_board_lesson: [lessons_board: [classrooms_grade: :classroom]])
        .joins(:teacher_discipline_classroom)
        .joins('INNER JOIN disciplines d ON d.id = teacher_discipline_classrooms.discipline_id')
        .where(classrooms: { id: classroom_id })
        .where('d.id IN (?)', discipline_ids)
        .where(teacher_discipline_classrooms: { active: true, discarded_at: nil })
        .where('lessons_boards.discarded_at IS NULL')
        .where.not(weekday: nil)
        .where.not(teacher_discipline_classroom_id: nil)
      query = query.where(teacher_discipline_classrooms: { teacher_id: teacher_ids }) if teacher_ids.present?
      query = query.where(classrooms: { year: @school_year }) if @school_year.present?
      query = query.where(lessons_boards: { period: period_values }) if period_values.present?
      query.distinct.pluck('d.id', :weekday)
    end
  end

  def process_infantil_classroom(classroom, knowledge_area_ids, school_calendar, start_date, end_date, is_general_frequency, all_school_days, today, grade_id, teacher_id)
    results = []
    
    return results if knowledge_area_ids.blank?

    teacher = Teacher.find_by(id: teacher_id)
    return results unless teacher

    record_scope = infantil_pending_record_scope(classroom, teacher_id, knowledge_area_ids)
    record_teacher_ids = record_scope[:teacher_ids]
    record_periods = record_scope[:periods]

    # Frequência geral: nome no quadro do turno limita os dias da pendência.
    # Sem o nome nesse turno, usa os dias das disciplinas dela no quadro.
    knowledge_area_weekdays, knowledge_area_discarded_weekdays =
      if is_general_frequency
        infantil_general_pending_weekdays(classroom.id, knowledge_area_ids, teacher_id, record_periods)
      else
        infantil_knowledge_area_weekdays(classroom.id, knowledge_area_ids, [teacher_id], record_periods)
      end

    # Frequência do turno, ou lançada por um professor desse turno (inclusive o substituído).
    general_freq_dates = Set.new
    general_makeup_entry_dates = Set.new
    if is_general_frequency
      general_freq_dates, general_makeup_entry_dates = infantil_general_frequency_split(
        classroom, start_date, end_date, today, record_teacher_ids, record_periods
      )
    end

    # Conteúdo antigo da área pode estar gravado por disciplina.
    # Vale o lançamento de quem ocupa o turno, inclusive de quem foi substituído.
    started_as_discipline = DisciplineContentRecord
      .by_teacher_id(record_teacher_ids)
      .by_classroom_id(classroom.id)
      .exists?
    
    # Conteúdo da área feito por quem é do turno, inclusive professor anterior.
    content_data = KnowledgeAreaContentRecord
      .joins(:content_record)
      .joins(:knowledge_areas)
      .where(content_records: { classroom_id: classroom.id, teacher_id: record_teacher_ids })
      .where(knowledge_areas: { id: knowledge_area_ids })
      .where('content_records.record_date >= ? AND content_records.record_date <= ? AND content_records.record_date <= ?', start_date, end_date, today)
      .pluck('knowledge_areas.id', 'content_records.record_date', 'content_records.entry_type')

    all_contents_by_knowledge_area = Hash.new { |hash, key| hash[key] = Set.new }
    all_makeup_contents_by_knowledge_area = Hash.new { |hash, key| hash[key] = Set.new }
    content_data.each do |knowledge_area_id, record_date, entry_type|
      date = record_date.to_date
      all_contents_by_knowledge_area[knowledge_area_id] << date
      if entry_type.to_s == ContentRecordEntryTypes::MAKEUP
        all_makeup_contents_by_knowledge_area[knowledge_area_id] << date
      end
    end
    
    # Se o professor iniciou preenchimento por disciplina, buscar também registros por disciplina
    # Buscar disciplinas que pertencem às áreas de conhecimento
    discipline_ids_by_knowledge_area = {}
    all_contents_by_discipline = {}
    all_makeup_contents_by_discipline = {}
    if started_as_discipline
      knowledge_area_ids.each do |knowledge_area_id|
        discipline_ids = Discipline.where(knowledge_area_id: knowledge_area_id)
                                   .not_grouper
                                   .not_descriptor
                                   .pluck(:id)
        discipline_ids_by_knowledge_area[knowledge_area_id] = discipline_ids
      end
      
      # Buscar conteúdos por disciplina em batch
      all_discipline_ids = discipline_ids_by_knowledge_area.values.flatten.uniq
      if all_discipline_ids.any?
        discipline_content_data = DisciplineContentRecord
          .joins(:content_record)
          .where(content_records: { classroom_id: classroom.id, teacher_id: record_teacher_ids })
          .where(discipline_id: all_discipline_ids)
          .where('content_records.record_date >= ? AND content_records.record_date <= ? AND content_records.record_date <= ?', start_date, end_date, today)
          .pluck(:discipline_id, 'content_records.record_date', 'content_records.entry_type')

        all_contents_by_discipline = Hash.new { |hash, key| hash[key] = Set.new }
        all_makeup_contents_by_discipline = Hash.new { |hash, key| hash[key] = Set.new }
        discipline_content_data.each do |discipline_id, record_date, entry_type|
          date = record_date.to_date
          all_contents_by_discipline[discipline_id] << date
          if entry_type.to_s == ContentRecordEntryTypes::MAKEUP
            all_makeup_contents_by_discipline[discipline_id] << date
          end
        end
      end
    end

    # Processar cada área de conhecimento
    knowledge_area_ids.each do |knowledge_area_id|
      knowledge_area = KnowledgeArea.find_by(id: knowledge_area_id)
      next unless knowledge_area

      # Verificar se a área de conhecimento tem weekdays no quadro de aulas
      # Se não houver weekdays, não há pendências
      area_weekdays = knowledge_area_weekdays[knowledge_area_id] || []
      area_discarded_weekdays = knowledge_area_discarded_weekdays[knowledge_area_id] || []

      # Mapear weekdays excluídos para números (sempre necessário para quadros descartados)
      discarded_weekday_numbers = weekday_names_to_numbers(area_discarded_weekdays)
      weekday_numbers = weekday_names_to_numbers(area_weekdays)

      if area_weekdays.empty? && area_discarded_weekdays.empty?
        school_days_for_content = []
        school_days_for_frequency = []
      else
        # data <= arquivamento (até quando funcionou) => arquivado; depois => ativo
        archive_date = lessons_board_archive_date(classroom.id)
        school_days_for_content = school_days_by_board_archive_date(
          all_school_days, weekday_numbers, discarded_weekday_numbers, archive_date
        )
        school_days_for_frequency = is_general_frequency ? school_days_for_content : []
      end
      
      # Obter dias que estão em quadros excluídos
      # IMPORTANTE: Para sábados mapeados, usar o dia equivalente ao invés do próprio sábado
      school_days_discarded = all_school_days.select { |date| discarded_weekday_numbers.include?(get_equivalent_weekday_number(date)) }
      optional_holiday_makeup_dates = Set.new
      area_general_makeup_dates = if is_general_frequency
                                    general_makeup_dates_for(
                                      general_makeup_entry_dates,
                                      general_freq_dates,
                                      school_days_for_frequency
                                    )
                                  end

      # Obter frequências registradas
      if @count_only
        if is_general_frequency
          frequency_dates_set = general_freq_dates
        else
          frequency_dates_set = Set.new # Turmas infantis geralmente usam frequência geral
        end

        content_dates_set = all_contents_by_knowledge_area[knowledge_area_id] || Set.new
        makeup_content_dates = all_makeup_contents_by_knowledge_area[knowledge_area_id] || Set.new
        
        # Se o professor iniciou preenchimento por disciplina, também verificar registros por disciplina
        if started_as_discipline
          discipline_ids = discipline_ids_by_knowledge_area[knowledge_area_id] || []
          discipline_content_dates = Set.new
          discipline_makeup_dates = Set.new
          discipline_ids.each do |discipline_id|
            discipline_content_dates.merge(all_contents_by_discipline[discipline_id] || Set.new)
            discipline_makeup_dates.merge(all_makeup_contents_by_discipline[discipline_id] || Set.new)
          end
          # Combinar datas de área de conhecimento e disciplina
          content_dates_set = content_dates_set + discipline_content_dates
          makeup_content_dates = makeup_content_dates + discipline_makeup_dates
        end
        regular_content_dates = content_dates_set - makeup_content_dates

        # Calcular pendências baseado apenas no quadro ativo
        pending_frequency_dates = school_days_for_frequency.select { |date| date <= today && !frequency_dates_set.include?(date) }.to_a
        pending_content_dates = school_days_for_content.select { |date| date <= today && !regular_content_dates.include?(date) }.to_a
        
        # Lançamento em dia que continua letivo não fecha outro dia da semana.
        # Só compensa pendência o registro de um dia que saiu do quadro.
        frequency_dates_in_discarded = frequency_dates_set.select do |date|
          school_days_discarded.include?(date) && !school_days_for_frequency.include?(date)
        end
        
        # Para cada data pendente do quadro ativo, verificar se há registro do quadro excluído na mesma semana
        removed_frequency_count = 0
        pending_frequency_dates.reject! do |pending_date|
          pending_week = get_week_number(pending_date)
          has_discarded_in_same_week = frequency_dates_in_discarded.any? do |discarded_date|
            discarded_week = get_week_number(discarded_date)
            if discarded_week == pending_week
              true
            else
              false
            end
          end
          if has_discarded_in_same_week
            removed_frequency_count += 1
          end
          has_discarded_in_same_week
        end
        
        content_dates_in_discarded = content_dates_set.select do |date|
          school_days_discarded.include?(date) && !school_days_for_content.include?(date)
        end
        
        # Conteúdo de outro dia letivo da semana não fecha o dia sem registro.
        removed_content_count = 0
        pending_content_dates.reject! do |pending_date|
          pending_week = get_week_number(pending_date)
          has_discarded_in_same_week = content_dates_in_discarded.any? do |discarded_date|
            get_week_number(discarded_date) == pending_week
          end
          if has_discarded_in_same_week
            removed_content_count += 1
          end
          has_discarded_in_same_week
        end
        
        # Filtrar sábados pendentes baseado em eventos cadastrados
        pending_frequency_dates = filter_saturdays_by_events(pending_frequency_dates, classroom, school_calendar)
        pending_content_dates = filter_saturdays_by_events(pending_content_dates, classroom, school_calendar)
        holiday_pending = apply_optional_holiday_pending!(
          pending_frequency_dates, pending_content_dates,
          classroom, classroom.period, start_date, end_date, today,
          school_days_for_frequency: school_days_for_frequency,
          school_days_for_content: school_days_for_content,
          makeup_content_dates: makeup_content_dates,
          frequency_dates_set: frequency_dates_set,
          content_dates_set: content_dates_set,
          general_makeup_dates: area_general_makeup_dates,
          frequency_weekday_numbers: weekday_numbers,
          content_weekday_numbers: weekday_numbers,
          discarded_weekday_numbers: discarded_weekday_numbers
        )
      else
        # Modo completo: frequência e conteúdo do turno, ou de quem ocupou esse turno.
        frequencies = is_general_frequency ? general_freq_dates.to_a : []

        content_records, makeup_content_dates = content_dates_and_makeups(
          KnowledgeAreaContentRecord
            .joins(:content_record)
            .joins(:knowledge_areas)
            .where(content_records: { classroom_id: classroom.id, teacher_id: record_teacher_ids })
            .where(knowledge_areas: { id: knowledge_area_id })
            .where('content_records.record_date >= ? AND content_records.record_date <= ?', start_date, end_date)
            .pluck('content_records.record_date', 'content_records.entry_type')
        )
        
        # Se o professor iniciou preenchimento por disciplina, também buscar registros por disciplina
        if started_as_discipline
          discipline_ids = discipline_ids_by_knowledge_area[knowledge_area_id] || []
          if discipline_ids.any?
            discipline_records, discipline_makeups = content_dates_and_makeups(
              DisciplineContentRecord
                .joins(:content_record)
                .where(content_records: { classroom_id: classroom.id, teacher_id: record_teacher_ids })
                .where(discipline_id: discipline_ids)
                .where('content_records.record_date >= ? AND content_records.record_date <= ?', start_date, end_date)
                .pluck('content_records.record_date', 'content_records.entry_type')
            )
            content_records = (content_records + discipline_records).uniq
            makeup_content_dates += discipline_makeups
          end
        end
        regular_content_dates = content_records.to_set - makeup_content_dates

        # Calcular dias pendentes baseado apenas no quadro ativo
        pending_frequency_dates = (school_days_for_frequency - frequencies).select { |date| date <= today }
        pending_content_dates = school_days_for_content.select { |date| date <= today && !regular_content_dates.include?(date) }
        
        # Identificar registros em datas de quadro excluído
        frequency_dates_in_discarded = frequencies.select { |date| school_days_discarded.include?(date) && !school_days_for_frequency.include?(date) }
        
        # Para cada data pendente do quadro ativo, verificar se há registro do quadro excluído na mesma semana
        removed_frequency_count = 0
        pending_frequency_dates.reject! do |pending_date|
          pending_week = get_week_number(pending_date)
          has_discarded_in_same_week = frequency_dates_in_discarded.any? do |discarded_date|
            discarded_week = get_week_number(discarded_date)
            if discarded_week == pending_week
              true
            else
              false
            end
          end
          if has_discarded_in_same_week
            removed_frequency_count += 1
          end
          has_discarded_in_same_week
        end
        
        content_dates_in_discarded = content_records.select { |date| school_days_discarded.include?(date) && !school_days_for_content.include?(date) }
        
        # Para cada data pendente do quadro ativo, verificar se há registro do quadro excluído na mesma semana
        removed_content_count = 0
        pending_content_dates.reject! do |pending_date|
          pending_week = get_week_number(pending_date)
          has_discarded_in_same_week = content_dates_in_discarded.any? do |discarded_date|
            discarded_week = get_week_number(discarded_date)
            if discarded_week == pending_week
              true
            else
              false
            end
          end
          if has_discarded_in_same_week
            removed_content_count += 1
          end
          has_discarded_in_same_week
        end
        
        # Filtrar sábados pendentes baseado em eventos cadastrados
        pending_frequency_dates = filter_saturdays_by_events(pending_frequency_dates, classroom, school_calendar)
        pending_content_dates = filter_saturdays_by_events(pending_content_dates, classroom, school_calendar)
        holiday_pending = apply_optional_holiday_pending!(
          pending_frequency_dates, pending_content_dates,
          classroom, classroom.period, start_date, end_date, today,
          school_days_for_frequency: school_days_for_frequency,
          school_days_for_content: school_days_for_content,
          makeup_content_dates: makeup_content_dates,
          frequency_dates_set: frequencies,
          content_dates_set: content_records,
          general_makeup_dates: area_general_makeup_dates,
          frequency_weekday_numbers: weekday_numbers,
          content_weekday_numbers: weekday_numbers,
          discarded_weekday_numbers: discarded_weekday_numbers
        )
      end

      optional_holiday_makeup_dates = holiday_pending[:makeups]
      frequency_groups = holiday_pending[:groups][:frequency]
      content_groups = holiday_pending[:groups][:content]
      regular_pending_frequency_dates = holiday_pending[:regular_frequency]
      regular_pending_content_dates = holiday_pending[:regular_content]
      pending_content_dates = reject_regular_content_already_recorded(
        pending_content_dates,
        content_groups,
        started_as_discipline,
        classroom,
        discipline_ids_by_knowledge_area[knowledge_area_id],
        today,
        record_teacher_ids
      )
      frequency_labels = OptionalHoliday.format_pending_dates(
        pending_frequency_dates,
        groups: frequency_groups,
        regular_dates: regular_pending_frequency_dates,
        makeup_dates: optional_holiday_makeup_dates
      )
      content_labels = OptionalHoliday.format_pending_dates(
        pending_content_dates,
        groups: content_groups,
        regular_dates: regular_pending_content_dates,
        makeup_dates: optional_holiday_makeup_dates
      )
      pending_frequency_count = frequency_labels.size
      pending_content_count = content_labels.size

      # Calcular carga horária (para turmas infantis, usar aproximação)
      weekly_hours = 0 # Turmas infantis não têm quadro de aulas
      weeks_in_period = calculate_weeks_in_period(start_date, end_date, school_days_for_content)
      total_workload = weekly_hours * weeks_in_period

      result = {
        teacher_id: teacher_id,
        teacher_name: teacher.name,
        discipline_id: nil, # Para áreas de conhecimento, não há discipline_id
        knowledge_area_id: knowledge_area_id, # ID da área de conhecimento
        discipline_name: knowledge_area.to_s,
        classroom_id: classroom.id,
        classroom_name: classroom.description,
        unity_id: classroom.unity.id,
        unity_name: classroom.unity.name,
        period: nil,
        total_workload: total_workload,
        in_lessons_board: area_weekdays.any?,
        frequency_by_discipline: !is_general_frequency,
        pending_frequency_count: pending_frequency_count,
        pending_content_count: pending_content_count
      }
      
      if !@count_only || @include_dates
        result[:pending_frequency_dates] = pending_frequency_dates.sort
        result[:pending_content_dates] = pending_content_dates.sort
        result[:pending_frequency_labels] = frequency_labels
        result[:pending_content_labels] = content_labels
        result[:optional_holiday_makeup_dates] = optional_holiday_makeup_dates.to_a
        result[:optional_holiday_frequency_groups] = frequency_groups
        result[:optional_holiday_content_groups] = content_groups
        result[:regular_pending_frequency_dates] = regular_pending_frequency_dates
        result[:regular_pending_content_dates] = regular_pending_content_dates
      end
      
      results << result
    end

    results
  end
end

